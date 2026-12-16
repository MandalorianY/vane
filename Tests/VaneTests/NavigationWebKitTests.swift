import AppKit
import WebKit
import XCTest
@testable import vane
@testable import VaneSpaceTools

/// Real WebKit plus deterministic replay of callbacks retained from actual loads.
@MainActor final class NavigationWebKitTests: XCTestCase {
    var server: NavigationHTTPFixture!
    var tab: Tab!
    private var nativeFixtureProfiles: Set<UUID> = []

    override func setUp() async throws {
        TestEnvironment.prepare()
        _ = NSApplication.shared
        WebKitStartup.prepare()
        server = try NavigationHTTPFixture()
        try await compatibilityWait { self.server.port != nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        tab = Tab(popup: config, isPrivate: false, profileID: UUID())
        nativeFixtureProfiles.insert(tab.profileID)
    }

    override func tearDown() async throws {
        tab.tearDown()
        tab = nil
        server.stop()
        server = nil
        let profiles = nativeFixtureProfiles
        nativeFixtureProfiles.removeAll()
        try await NativeFixtureProfileCleanup.release(profiles)
    }

    @discardableResult func load(_ path: String) async throws -> WKNavigation {
        let navigation = try XCTUnwrap(tab.web.load(URLRequest(url: try server.url(path))))
        try await compatibilityWait { self.tab.web.url == (try self.server.url(path)) && !self.tab.loading && !self.tab.web.isLoading }
        return navigation
    }

    private func bannerPage(_ html: String, check: () async throws -> Void) async throws {
        let previous = NSApp.activationPolicy()
        let loop = try await NativeFixtureApplicationLoop.acquire(activationPolicy: .accessory)
        defer { NSApp.setActivationPolicy(previous) }
        let window = NSWindow(contentRect: CGRect(x: 80, y: 120, width: 720, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let web = tab.web
        window.contentView = web
        let profile = tab.profileID
        var failure: (any Error)?
        do {
            try await LibraryFocusFixture.admitForeground(window)
            try await compatibilityWait {
                NativeFixtureMountAdmission.surfaceReady(web, in: window) && window.isKeyWindow && NSApp.isActive
            }
            server.pages["/banner"] = """
                <title>Banner</title><body><main>Control</main>
                <script>window.pressed=[]; document.addEventListener('click', e => {
                  e.preventDefault(); pressed.push(e.target.innerText)
                }, true)</script>
                \(html)
                """
            try await load("/banner")
            try await compatibilityWait {
                guard web.window === window, window.isKeyWindow, SiteBoosts.document(for: self.tab)?.scriptRan == true else { return false }
                return try await web.evaluateJavaScript("document.visibilityState") as? String == "visible"
            }
            try await check()
        } catch { failure = error }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        UserDefaults.vane.removeObject(forKey: SitePolicy.key(profile))
        UserDefaults.vane.removeObject(forKey: CookieBannerMode.key(profile))
        do { try await loop.close() }
        catch { if failure == nil { throw error }; XCTFail("Loop cleanup failed: \(error)") }
        if let failure { throw failure }
    }

    func testCookieBannerLateFrenchRejectionAndNoSecondClick() async throws {
        try await bannerPage("<div id='onetrust-banner-sdk'><button>Accept all</button></div>") {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "review" }
            CookieBannerMode.set(.reject, for: tab.profileID)
            _ = try await tab.web.evaluateJavaScript("""
                document.querySelector('#onetrust-banner-sdk').insertAdjacentHTML('beforeend',
                    '<button id="onetrust-reject-all-handler">Tout refuser</button>')
                """)
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "clicked" }
            // Simulate BFCache re-entry. The new native document must receive
            // the prior decision, not issue a second click on the still-live button.
            let original = try XCTUnwrap(SiteBoosts.document(for: tab))
            _ = try await tab.web.evaluateJavaScript("""
                window.dispatchEvent(new PageTransitionEvent('pagehide', {persisted:true}));
                window.dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}));
                """)
            try await compatibilityWait {
                guard let restored = SiteBoosts.document(for: self.tab) else { return false }
                return restored !== original && restored.bannerResult == "clicked"
            }
            let clicks = try await tab.web.evaluateJavaScript("pressed") as? [String]
            XCTAssertEqual(clicks, ["Tout refuser"])
        }
    }

    func testCookieBannerRejectSkipsMisleadingLabelsFormsAndUnrelatedControls() async throws {
        CookieBannerMode.set(.reject, for: tab.profileID)
        try await bannerPage("""
            <button id="cn-refuse-cookie">Reject all</button>
            <div id="didomi-notice"><button id="didomi-notice-disagree-button">Accept all</button></div>
            <div id="cookie-notice"><button id="cn-refuse-cookie" aria-label="Accept">Decline</button></div>
            <div class="cky-consent-container"><form><button class="cky-btn-reject">Reject</button></form></div>
            <div id="onetrust-banner-sdk"><button id="onetrust-reject-all-handler" disabled>Reject all</button></div>
            <div id="CybotCookiebotDialog"><button id="CybotCookiebotDialogBodyButtonDecline">Only necessary cookies</button></div>
            """) {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "clicked" }
            let clicks = try await tab.web.evaluateJavaScript("pressed") as? [String]
            XCTAssertEqual(clicks, ["Only necessary cookies"])
        }
    }

    func testCookieBannerHideAndLiveSiteException() async throws {
        try await bannerPage("""
            <aside id="cookie-notice" style="position:fixed;bottom:0;display:flex">This site uses cookies.</aside>
            """) {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "hidden" }
            let origin = try XCTUnwrap(tab.currentURL.flatMap(SiteBoosts.origin))
            var policy = SitePolicy()
            policy.cookieBanners = CookieBannerMode.off
            try await policy.save(origin, tab: tab)
            try await compatibilityWait {
                try await self.tab.web.evaluateJavaScript("document.querySelector('aside').style.display") as? String == "flex"
            }
            let clicks = try await tab.web.evaluateJavaScript("pressed") as? [String]
            XCTAssertEqual(clicks, [])
            try await SitePolicy().save(origin, tab: tab)
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "hidden" }
            let control = try await tab.web.evaluateJavaScript("document.querySelector('main').innerText") as? String
            XCTAssertEqual(control, "Control")
        }
    }

    func testCookieBannerRestoresNoticeThatGainsChoices() async throws {
        try await bannerPage("<aside id='cookie-banner' style='position:fixed;bottom:0'>We use cookies</aside>") {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "hidden" }
            _ = try await tab.web.evaluateJavaScript("""
                document.querySelector('aside').insertAdjacentHTML('beforeend', '<a href="/choices">Privacy choices</a>')
                """)
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "review" }
            let visible = try await tab.web.evaluateJavaScript("document.querySelector('aside').offsetHeight > 0") as? Bool
            XCTAssertEqual(visible, true)
        }
    }

    func testCookieBannerDoesNotHideLockedOrModalPages() async throws {
        try await bannerPage("""
            <style>body {overflow:hidden}</style>
            <aside role="dialog" aria-modal="true" id="cookie-notice" style="position:fixed;bottom:0">Cookies</aside>
            """) {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "review" }
            let state = try await tab.web.evaluateJavaScript("""
                [getComputedStyle(document.body).overflowY, getComputedStyle(document.querySelector('aside')).display]
                """) as? [String]
            XCTAssertEqual(state, ["hidden", "block"])
        }
    }

    func testCookieBannerOpenShadowRootAndOriginOverride() async throws {
        try await bannerPage("""
            <div id="usercentrics-root"></div>
            <script>
            const root = document.getElementById('usercentrics-root').attachShadow({mode:'open'});
            root.innerHTML = '<button data-testid="uc-deny-all-button">Alle ablehnen</button>';
            root.addEventListener('click', () => document.title = 'Denied');
            </script>
            """) {
            try await compatibilityWait { SiteBoosts.document(for: self.tab)?.bannerResult == "review" }
            let origin = try XCTUnwrap(tab.currentURL.flatMap(SiteBoosts.origin))
            var policy = SitePolicy()
            policy.cookieBanners = .reject
            try await policy.save(origin, tab: tab)
            try await compatibilityWait { self.tab.web.title == "Denied" }
            XCTAssertEqual(CookieBannerMode.setting(tab.profileID), .hide)
        }
    }

    func testRequestCookieRuleBlocksOnlyWhileEnabled() async throws {
        server.pages["/start"] = "<title>Start</title>"
        server.responseHeaders["/start"] = ["Set-Cookie": "fixture=sample; Path=/"]
        try await load("/start")
        let origin = try XCTUnwrap(tab.currentURL.flatMap(SiteBoosts.origin))
        defer {
            UserDefaults.vane.removeObject(forKey: SitePolicy.key(tab.profileID))
            SitePolicy.forget(tab.profileID)
        }
        for (index, blocked) in [false, true, false].enumerated() {
            var policy = SitePolicy()
            policy.blockCookies = blocked
            try await policy.save(origin, tab: tab)
            if blocked {
                SitePolicy.forget(tab.profileID)
                XCTAssertTrue(policy.inactive(for: tab.profileID))
                await SitePolicy.prepare(profiles: [tab.profileID])
                Blocker.reattachAll()
                XCTAssertFalse(policy.inactive(for: tab.profileID))
            }
            let path = "/page-\(index)", resource = "/pixel-\(index)"
            server.pages[path] = "<title>Test</title><img src='\(resource)'>"
            server.pages[resource] = "image"
            try await load(path)
            try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET \(resource) ") } }
            let request = try XCTUnwrap(server.requests.first { $0.hasPrefix("GET \(resource) ") })
            XCTAssertEqual(request.contains("fixture=sample"), !blocked)
        }
    }

    func testWebsiteJavaScriptSettingAndReset() async throws {
        server.pages["/policy"] = "<title>Static</title><script>document.title='Dynamic'</script>"
        try await load("/policy")
        let origin = try XCTUnwrap(tab.currentURL.flatMap(SiteBoosts.origin))
        defer { UserDefaults.vane.removeObject(forKey: SitePolicy.key(tab.profileID)) }
        XCTAssertEqual(tab.web.title, "Dynamic")
        var policy = SitePolicy()
        policy.javascript = false
        try await policy.save(origin, tab: tab)
        server.pages["/blocked"] = server.pages["/policy"]
        try await load("/blocked")
        XCTAssertEqual(tab.web.title, "Static")
        try await SitePolicy().save(origin, tab: tab)
        try await load("/policy")
        XCTAssertEqual(tab.web.title, "Dynamic")
    }

    func testPOSTReloadRequiresConsentInsteadOfRepeatingSubmission() async throws {
        server.pages["/form"] = "<title>Form</title><form method='post' action='/submit'><input name='value' value='once'></form>"
        try await load("/form")
        _ = try await tab.web.evaluateJavaScript("document.forms[0].submit()")
        try await compatibilityWait { self.server.submissions.count == 1 && !self.tab.web.isLoading && !self.tab.loading }
        let probe = NavigationActionProbe(tab: tab)
        tab.web.navigationDelegate = probe
        tab.reload()
        try await Task.sleep(for: .milliseconds(500))
        print("NAVIGATION POST reload actions: \(probe.actions)")
        XCTAssertEqual(server.submissions.count, 1, "An invisible tab cannot consent to resubmitting a POST")
        tab.hardReload()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.submissions.count, 1, "Reload from origin also needs consent")
        try await load("/after-form")
        tab.back()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.submissions.count, 1, "History may restore a cached form result but cannot silently send it again")
        let location = try await tab.web.evaluateJavaScript("location.href") as? String
        XCTAssertEqual(tab.address, location)
    }

    func testSimulatedHTTPSFailureNeverClaimsSecureConnection() async throws {
        let failed = URL(string: "https://unreachable.invalid/page")!
        tab.show(URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: failed]), in: tab.web)
        try await compatibilityWait { self.tab.title == "Connection refused" && !self.tab.loading }
        let model = SiteControlModel(tab)
        XCTAssertNotEqual(model.glyph, "lock")
        XCTAssertNotEqual(model.connection, "Connection is secure")
        XCTAssertFalse(tab.history.recent().contains { $0.url == failed.absoluteString })
    }

    func testALocalPageCannotCopyAnotherLocalFileIntoDownloads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vane-local-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Downloads.manager(for: tab.profileID).destinationDirectory = root
        defer { Downloads.forget(tab.profileID); try? FileManager.default.removeItem(at: root) }
        let page = root.appendingPathComponent("page.html"), secret = root.appendingPathComponent("History.sqlite")
        try Data("SQLite format 3\u{0}".utf8).write(to: secret)
        try Data("<title>Local</title><a href='History.sqlite'>x</a>".utf8).write(to: page)
        tab.go(page)
        try await compatibilityWait { self.tab.title == "Local" && !self.tab.loading }
        _ = try await tab.web.evaluateJavaScript("location.href = 'History.sqlite'; void 0")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(Downloads.manager(for: tab.profileID).items.isEmpty)
    }

    func testADownloadLinkDownloadsOncePerInputWithoutLoading() async throws {
        server.pages["/report"] = "<title>Report</title>report"
        server.pages["/links"] = """
        <title>Links</title><a id="report" href="/report" download="report.txt">Report</a>
        """
        try await load("/links")
        let manager = Downloads.manager(for: tab.profileID)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vane-download-link-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        manager.destinationDirectory = root
        defer { manager.items.forEach { manager.cancel($0) }; Downloads.forget(tab.profileID); try? FileManager.default.removeItem(at: root) }
        let saved = AutoDownloads.lastInput
        defer { AutoDownloads.lastInput = saved }
        AutoDownloads.lastInput = saved + 1
        _ = try await tab.web.evaluateJavaScript("""
        const link = document.getElementById('report');
        link.click(); setTimeout(() => link.click(), 100); setTimeout(() => link.click(), 200); void 0
        """)
        try await compatibilityWait { !manager.items.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(manager.items.count, 1, "The page's own window is not on screen, so the second one is refused")
        XCTAssertEqual(server.requests.filter { $0.hasPrefix("GET /report ") }.count, 1)
        XCTAssertEqual(tab.web.url, try server.url("/links"))
    }

    func testPopupWithNoGestureIsBlockedAndOfferedUnlessTheSiteAllowsIt() async throws {
        var opened = 0
        var blocked: [URL?] = []
        tab.onPopup = { _, _, _ in opened += 1; return nil }
        tab.onPopupBlocked = { url, _ in blocked.append(url) }
        defer { tab.onPopup = nil; tab.onPopupBlocked = nil; SitePermissions.resetAll(profileID: tab.profileID) }
        tab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = Popup.readsGesture
        let page = "<title>Opener</title><script>window.open('/popup')</script>"
        let base = try server.url("/opener")
        // Block before anything has loaded: once Ask has shown a toast, the toast's own rate
        // limit would hide a Block that wrongly showed one too.
        let scope = try XCTUnwrap(SitePermissions.Scope(url: base, profileID: tab.profileID))
        SitePermissions.set(scope: scope, type: .popups, answer: false)
        tab.web.loadHTMLString(page, baseURL: base)
        try await compatibilityWait { self.tab.title == "Opener" && !self.tab.loading }
        XCTAssertEqual(opened, 0)
        XCTAssertTrue(blocked.isEmpty, "Block drops the popup without a toast")

        SiteControl.set(.popups, to: nil, on: tab)
        tab.web.loadHTMLString(page, baseURL: base)
        try await compatibilityWait { !blocked.isEmpty }
        XCTAssertEqual(blocked, [try server.url("/popup")])
        XCTAssertEqual(opened, 0)

        SiteControl.set(.popups, to: true, on: tab)
        tab.web.loadHTMLString(page, baseURL: base)
        try await compatibilityWait { opened == 1 }
        XCTAssertEqual(blocked.count, 1)
    }

    func testPageLeavingForAnAllowedSiteCannotBorrowItsPopupAllow() async throws {
        var opened = 0
        var blocked: [(URL?, SitePermissions.Scope?)] = []
        tab.onPopup = { _, _, _ in opened += 1; return nil }
        tab.onPopupBlocked = { blocked.append(($0, $1)) }
        defer {
            tab.onPopup = nil; tab.onPopupBlocked = nil
            server.heldPaths.remove("/held")
            SitePermissions.resetAll(profileID: tab.profileID)
        }
        tab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = Popup.readsGesture
        let destination = try server.url("/held")
        let allowed = try XCTUnwrap(SitePermissions.Scope(url: destination, profileID: tab.profileID))
        SitePermissions.set(scope: allowed, type: .popups, answer: true)
        server.heldPaths.insert("/held")
        try await attemptPopupBehindHeldNavigation(leaving: URL(string: "https://leaving.example/")!,
                                                   destination: destination)
        XCTAssertEqual(tab.web.url, destination, "the outgoing document is running behind a provisional destination")
        XCTAssertTrue(server.requests.contains { $0.hasPrefix("GET /held ") })
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(blocked.first?.1?.host, "leaving.example", "the toast names, and its Allow saves, the page that asked")
    }

    func testPageLeavingForAnotherOriginKeepsItsSilentPopupBlock() async throws {
        var opened = 0
        var blocked = 0
        tab.onPopup = { _, _, _ in opened += 1; return nil }
        tab.onPopupBlocked = { _, _ in blocked += 1 }
        defer {
            tab.onPopup = nil; tab.onPopupBlocked = nil
            server.heldPaths.remove("/held")
            SitePermissions.resetAll(profileID: tab.profileID)
        }
        tab.web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = Popup.readsGesture
        let leaving = try server.url("/blocked-opener")
        let destination = try server.url("/held", host: "localhost")
        let scope = try XCTUnwrap(SitePermissions.Scope(url: leaving, profileID: tab.profileID))
        SitePermissions.set(scope: scope, type: .popups, answer: false)
        server.heldPaths.insert("/held")
        try await attemptPopupBehindHeldNavigation(leaving: leaving, destination: destination)
        XCTAssertEqual(tab.web.url, destination, "the outgoing document is running behind a provisional destination")
        XCTAssertEqual(opened, 0)
        XCTAssertEqual(blocked, 0, "the outgoing document's Block remains silent while another origin loads")
    }

    /// One original compatibility budget covers document admission, navigation and the attempt.
    /// The page owns both timers: public native JavaScript evaluation carries a user gesture,
    /// so it may only write flags, never create a timer or invoke the action under test.
    private func attemptPopupBehindHeldNavigation(leaving: URL, destination: URL) async throws {
        let owner = tab!
        let web = owner.web
        let token = UUID().uuidString
        let deadline = ContinuousClock.now + .seconds(10)
        let navigation = NavigationActionProbe(tab: owner)
        let popup = NavigationPopupProbe(tab: owner)
        web.navigationDelegate = navigation
        web.uiDelegate = popup
        defer {
            web.navigationDelegate = owner
            web.uiDelegate = owner
        }
        func wait(_ phase: String, until condition: () async throws -> Bool) async throws {
            while ContinuousClock.now < deadline {
                if try await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("Outgoing popup fixture timed out at \(phase); url=\(web.url?.absoluteString ?? "nil"), loading=\(web.isLoading), heldRequests=\(server.requests.filter { $0.hasPrefix("GET /held ") }.count), SDKAttempts=\(popup.attempts.count)")
            throw NSError(domain: "CompatibilityTimeout", code: 1)
        }
        let page = """
        <script>
        const fixture = window.__outgoingPopupFixture = {
            token: '\(token)', navigate: false, popup: false, attempts: 0
        };
        const navigationTimer = setInterval(() => {
            if (!fixture.navigate) return;
            clearInterval(navigationTimer);
            location.href = '\(destination.absoluteString)';
        }, 20);
        const popupTimer = setInterval(() => {
            if (!fixture.popup) return;
            clearInterval(popupTimer);
            fixture.attempts++;
            window.open('/popup');
            document.title = 'Popup attempted';
        }, 20);
        </script>
        """
        web.loadHTMLString(page, baseURL: leaving)
        let untouchedOutgoingDocument = "window.__outgoingPopupFixture?.token === '\(token)' && location.href === '\(leaving.absoluteString)' && window.__outgoingPopupFixture.attempts === 0"
        try await wait("outgoing document") {
            guard self.tab === owner, owner.existingWeb === web, web.url == leaving,
                  owner.currentURL == leaving, !owner.loading, !web.isLoading else { return false }
            return try await web.evaluateJavaScript(untouchedOutgoingDocument) as? Bool == true
        }
        _ = try await web.evaluateJavaScript("window.__outgoingPopupFixture.navigate = true")
        try await wait("held provisional navigation") {
            guard self.tab === owner, owner.existingWeb === web, self.server.heldPaths.contains("/held"),
                  self.server.requests.contains(where: { $0.hasPrefix("GET /held ") }),
                  web.url == destination, owner.loading, web.isLoading else { return false }
            return try await web.evaluateJavaScript(untouchedOutgoingDocument) as? Bool == true
        }
        XCTAssertTrue(popup.attempts.isEmpty, "no popup may precede navigation admission")
        _ = try await web.evaluateJavaScript("window.__outgoingPopupFixture.popup = true")
        try await wait("page-owned popup and SDK callback") {
            owner.title == "Popup attempted" && !popup.attempts.isEmpty
        }
        XCTAssertEqual(popup.attempts.count, 1, "a real SDK request must reach Vane even when Block is silent")
        let attempt = try XCTUnwrap(popup.attempts.first)
        XCTAssertFalse(attempt.gesture, "the page-owned timer must not inherit native evaluation's user gesture")
        XCTAssertTrue(attempt.mainFrame)
        XCTAssertEqual(attempt.scheme, leaving.scheme)
        XCTAssertEqual(attempt.host, leaving.host)
        XCTAssertEqual(attempt.port, leaving.port ?? 0)
        XCTAssertEqual(attempt.provisionalURL, destination)
        XCTAssertTrue(attempt.loading)
        let exactOutgoingDocument = "window.__outgoingPopupFixture?.token === '\(token)' && location.href === '\(leaving.absoluteString)' && window.__outgoingPopupFixture.attempts === 1"
        let outgoing = try await web.evaluateJavaScript(exactOutgoingDocument) as? Bool
        XCTAssertEqual(outgoing, true)
        print("NAVIGATION_POPUP_ADMITTED requested=true outgoing=\(leaving.absoluteString) sdkSource=\(attempt.scheme)://\(attempt.host):\(attempt.port) gesture=\(attempt.gesture) sdkURL=\(attempt.provisionalURL?.absoluteString ?? "nil") loading=\(attempt.loading) attempts=\(popup.attempts.count)")
    }

    func testHeldCrossSiteNavigationRejectsEarlyAndRetiredURLUpdates() async throws {
        let old = try await load("/old")
        let shown = try server.url("/old")
        let destination = try server.url("/held", host: "localhost")
        server.heldPaths.insert("/held")
        tab.go(destination)
        try await compatibilityWait {
            self.server.requests.contains { $0.hasPrefix("GET /held ") } && self.tab.web.url == destination
        }
        let location = try await tab.web.evaluateJavaScript("location.href") as? String
        XCTAssertEqual(location, shown.absoluteString, "The provisional destination has no document yet")
        XCTAssertEqual(tab.address, shown.absoluteString)
        for callback in ["start", "commit", "finish"] {
            switch callback {
            case "start": tab.webView(tab.web, didStartProvisionalNavigation: old)
            case "commit": tab.webView(tab.web, didCommit: old)
            default: tab.webView(tab.web, didFinish: old)
            }
            XCTAssertEqual(tab.address, shown.absoluteString, "Retired \(callback) must not publish a provisional URL")
            XCTAssertEqual(tab.currentURL, shown, "Retired \(callback) must not change the saved page")
            XCTAssertTrue(tab.loading)
        }
        server.heldPaths.remove("/held")
        try await compatibilityWait { self.tab.title == "Page /held" && !self.tab.loading }
        XCTAssertEqual(tab.address, destination.absoluteString)
        XCTAssertEqual(tab.currentURL, destination)
    }

    func testFirstHeldLoadSurvivesSessionSnapshotAndPinning() async throws {
        let profile = UUID()
        nativeFixtureProfiles.insert(profile)
        let space = Space(name: "First navigation fixture", profileID: profile)
        XCTAssertTrue(ProfileManager.shared.saveSpaces([space], for: profile))
        let store = TabStore(profileID: profile, space: space, session: [])
        var stores = [store]
        defer {
            for owner in stores {
                owner.tabs.forEach { $0.tearDown() }
                owner.dropStashes()
                TabStore.all.removeAll { $0 === owner }
                SharedTabs.release(owner.tabs)
            }
            ExtensionHost.forget(profile)
        }
        let destination = try server.url("/first-held")
        server.heldPaths.insert("/first-held")
        let first = store.newBlankTab(loading: destination)
        XCTAssertEqual(first.currentURL, destination, "An explicit initial request must be restorable before policy runs")
        XCTAssertEqual(first.address, destination.absoluteString, "A tab without a document should identify its requested page")
        try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET /first-held ") } }
        XCTAssertTrue(Session.save())
        let file = ProfileManager.sessionURL(for: profile, in: Store.directory)
        var entries = Session.decode(try Data(contentsOf: file)).flatMap { $0 }
        XCTAssertEqual(entries.map(\.url), [destination.absoluteString])
        first.kind = .pinned
        store.savePins()
        XCTAssertEqual(first.homeURL, destination)
        XCTAssertTrue(Session.save())
        entries = Session.decode(try Data(contentsOf: file)).flatMap { $0 }
        XCTAssertEqual(entries.map(\.url), [destination.absoluteString])
        XCTAssertEqual(entries.first?.home, destination.absoluteString)
        XCTAssertEqual(ProfileManager.shared.spaces(for: profile).first?.pinnedTabURLs, [destination])
        first.tearDown()
        store.dropStashes()
        TabStore.all.removeAll { $0 === store }
        SharedTabs.release(store.tabs)
        let restored = TabStore(profileID: profile, space: space, session: entries)
        stores.append(restored)
        XCTAssertEqual(restored.tabs.count, 1)
        XCTAssertEqual(restored.tabs.first?.currentURL, destination)
        XCTAssertEqual(restored.tabs.first?.homeURL, destination)
        let restoredFirst = try XCTUnwrap(restored.tabs.first)
        restoredFirst.resume()
        server.heldPaths.remove("/first-held")
        try await compatibilityWait { restoredFirst.title == "Page /first-held" && !restoredFirst.loading }
        XCTAssertEqual(restoredFirst.currentURL, destination)
    }

    func testHeldCrossSiteHistoryRedirectKeepsCommittedAddress() async throws {
        // Force history traversal to fetch, rather than restoring a cached document.
        let preferences = tab.web.configuration.preferences
        guard preferences.responds(to: NSSelectorFromString("_setUsesPageCache:")) else {
            throw XCTSkip("WebKit page-cache control unavailable for held history fixture")
        }
        preferences.setValue(false, forKey: "usesPageCache")
        for menuJump in [false, true] {
            let suffix = menuJump ? "menu" : "back"
            let firstPath = "/history-first-\(suffix)"
            let heldPath = "/history-held-\(suffix)"
            server.pages[firstPath] = "<title>History first</title>"
            tab.go(try server.url(firstPath))
            try await compatibilityWait { self.tab.title == "History first" && !self.tab.loading }
            let item = try XCTUnwrap(tab.web.backForwardList.currentItem)
            let shown = try server.url("/history-other-\(suffix)", host: "localhost")
            tab.go(shown)
            try await compatibilityWait { self.tab.web.url == shown && !self.tab.loading && !self.tab.web.isLoading }
            let destination = try server.url(heldPath)
            server.redirects[firstPath] = destination
            server.heldPaths.insert(heldPath)
            if menuJump { _ = tab.web.go(to: item) }
            else { tab.back() }
            XCTAssertEqual(tab.currentURL, shown, "A history command must not publish its destination synchronously")
            try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET \(heldPath) ") } }
            XCTAssertEqual(tab.address, shown.absoluteString)
            XCTAssertEqual(tab.currentURL, shown)
            server.heldPaths.remove(heldPath)
            try await compatibilityWait { self.tab.title == "Page \(heldPath)" && !self.tab.loading }
            XCTAssertEqual(tab.currentURL, destination)
            XCTAssertEqual(tab.address, destination.absoluteString)
        }
    }

    func testOldDocumentHistoryMutationCannotUnlockHeldNavigation() async throws {
        try await load("/live-document")
        let shown = try server.url("/live-document")
        let destination = try server.url("/first-held", host: "localhost")
        server.redirects["/first-held"] = try server.url("/second-held", host: "localhost")
        server.heldPaths = ["/first-held", "/second-held"]
        tab.go(destination)
        try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET /first-held ") } }
        _ = try await tab.web.evaluateJavaScript("history.pushState({}, '', '/mutated#section')")
        server.heldPaths.remove("/first-held")
        try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET /second-held ") } }
        XCTAssertEqual(tab.currentURL?.host, shown.host)
        XCTAssertEqual(URL(string: tab.address)?.host, shown.host)
        tab.stop()
        let actual = try await tab.web.evaluateJavaScript("location.href") as? String
        try await compatibilityWait { self.tab.address == actual }
        XCTAssertEqual(tab.currentURL?.absoluteString, actual)
        XCTAssertEqual(actual, try server.url("/mutated#section").absoluteString)
    }

    func testPageInitiatedCrossSiteNavigationKeepsDisplayedOrigin() async throws {
        try await load("/initiator")
        let shown = try server.url("/initiator")
        let destination = try server.url("/page-held", host: "localhost")
        server.heldPaths.insert("/page-held")
        _ = try await tab.web.evaluateJavaScript("location.href = '\(destination.absoluteString)'; void 0")
        try await compatibilityWait { self.server.requests.contains { $0.hasPrefix("GET /page-held ") } }
        XCTAssertEqual(tab.address, shown.absoluteString)
        XCTAssertEqual(tab.currentURL, shown)
        server.heldPaths.remove("/page-held")
        try await compatibilityWait { self.tab.title == "Page /page-held" && !self.tab.loading }
        XCTAssertEqual(tab.currentURL, destination)
    }

    func testNewNavigationDismissesPendingHTTPAuthentication() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tab.web
        window.orderFront(nil)
        defer { window.close() }
        server.authPaths.insert("/auth")
        tab.go(try server.url("/auth"))
        try await compatibilityWait { window.attachedSheet != nil }
        tab.go(try server.url("/after-auth"))
        try await compatibilityWait { self.tab.title == "Page /after-auth" && !self.tab.loading && window.attachedSheet == nil }
        XCTAssertEqual(tab.address, try server.url("/after-auth").absoluteString)
        XCTAssertFalse(server.requests.contains { $0.lowercased().contains("authorization:") })
    }

    func testRestoringSimulatedHTTPSFailureDoesNotRegainSecureClaim() async throws {
        let failed = URL(string: "https://unreachable.invalid/restore")!
        tab.show(URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: failed]), in: tab.web)
        try await compatibilityWait { self.tab.title == "Connection refused" && !self.tab.loading }
        let restored = Tab(isPrivate: true, profileID: UUID())
        defer { restored.tearDown() }
        restored.park(url: failed, tab.snapshot)
        restored.resume()
        try await compatibilityWait { !restored.web.isLoading && !restored.loading && restored.title != "New Tab" }
        print("NAVIGATION restored failure: title=\(restored.title), connection=\(SiteControlModel(restored).connection)")
        XCTAssertNotEqual(SiteControlModel(restored).glyph, "lock")
        XCTAssertNotEqual(SiteControlModel(restored).connection, "Connection is secure")
    }

}

@MainActor private final class NavigationActionProbe: NSObject, WKNavigationDelegate {
    let tab: Tab
    var actions: [String] = []
    init(tab: Tab) { self.tab = tab }
    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        actions.append("type=\(action.navigationType.rawValue) method=\(action.request.httpMethod ?? "nil")")
        tab.webView(web, decidePolicyFor: action, decisionHandler: decisionHandler)
    }
    func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        tab.webView(web, decidePolicyFor: response, decisionHandler: decisionHandler)
    }
    func webView(_ web: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) { tab.webView(web, didReceiveServerRedirectForProvisionalNavigation: navigation) }
    func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { tab.webView(web, didStartProvisionalNavigation: navigation) }
    func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) { tab.webView(web, didCommit: navigation) }
    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { tab.webView(web, didFinish: navigation) }
    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { tab.webView(web, didFailProvisionalNavigation: navigation, withError: error) }
}

/// Observe the public WebKit action and forward it unchanged through production policy.
@MainActor private final class NavigationPopupProbe: NSObject, WKUIDelegate {
    struct Attempt {
        let gesture: Bool
        let mainFrame: Bool
        let scheme: String
        let host: String
        let port: Int
        let provisionalURL: URL?
        let loading: Bool
    }
    let tab: Tab
    var attempts: [Attempt] = []
    init(tab: Tab) { self.tab = tab }
    func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let source = action.sourceFrame.securityOrigin
        attempts.append(Attempt(gesture: Popup.userInitiated(action), mainFrame: action.sourceFrame.isMainFrame,
                                scheme: source.protocol, host: source.host, port: source.port,
                                provisionalURL: web.url, loading: web.isLoading))
        return tab.webView(web, createWebViewWith: configuration, for: action, windowFeatures: windowFeatures)
    }
}
