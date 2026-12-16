import XCTest
import WebKit
@testable import vane
@testable import VaneSpaceTools

@MainActor final class QuickSiteTests: XCTestCase {
    func testCookieBannerDefaultsAndLegacySettings() throws {
        let old = Data(#"{"javascript":false,"pauseAutoplay":true,"blockFonts":false,"blockCookies":true}"#.utf8)
        let decoded = try JSONDecoder().decode(SitePolicy.self, from: old)
        XCTAssertNil(decoded.cookieBanners)
        XCTAssertFalse(decoded.javascript)
        XCTAssertTrue(decoded.blockCookies)
        let profile = UUID()
        defer { UserDefaults.vane.removeObject(forKey: CookieBannerMode.key(profile)) }
        CookieBannerMode.set(.reject, for: profile)
        XCTAssertEqual(CookieBannerMode.setting(profile), .reject)
        XCTAssertEqual(CookieBannerMode.setting(UUID()), .hide)
        XCTAssertEqual(CookieBannerMode.setting(Profile.incognito.id), .hide)
    }

    func testTweaksPreserveAdvancedBoostAndHiddenElements() {
        var value = SiteBoost(font: "Georgia", textScale: 1.2, hidden: ["#banner"], css: "p { color: red }", script: "custom")
        value.unstick = true
        value.unstick = true
        XCTAssertTrue(value.unstick)
        value.resetAppearance()
        XCTAssertEqual(value, SiteBoost(hidden: ["#banner"], css: "p { color: red }", script: "custom"))
    }

    func testPoliciesAreOriginAndProfileScopedAndRemovedOnReset() async throws {
        TestEnvironment.prepare()
        let profile = UUID(), tab = Tab(profileID: profile)
        let origin = "https://example.org:8443"
        tab.park(url: URL(string: origin + "/docs")!, .init())
        defer {
            tab.tearDown()
            UserDefaults.vane.removeObject(forKey: SitePolicy.key(profile))
            SitePolicy.forget(profile)
            Store.forget(profile)
        }
        var policy = SitePolicy()
        policy.blockCookies = true
        policy.blockFonts = true
        policy.cookieBanners = .reject
        policy.javascript = false
        policy.pauseAutoplay = true
        try await policy.save(origin, tab: tab)
        XCTAssertEqual(SitePolicy.read(origin, tab: tab), policy)
        XCTAssertEqual(SitePolicy.read("https://example.org", tab: tab), SitePolicy())
        XCTAssertTrue(SitePolicy.policies(UUID()).isEmpty)
        XCTAssertNotNil(SitePolicy.list(profile))
        SitePolicy.forget(profile)
        await SitePolicy.prepare(profiles: [profile])
        XCTAssertNotNil(SitePolicy.list(profile))
        try await SitePolicy().save(origin, tab: tab)
        XCTAssertNil(SitePolicy.list(profile))
        XCTAssertNil(UserDefaults.vane.data(forKey: SitePolicy.key(profile)))
    }

    func testPrivateSessionNeverWritesToDefaults() async throws {
        TestEnvironment.prepare()
        let tab = Tab(isPrivate: true, profileID: Profile.incognito.id)
        defer { tab.tearDown(); SitePolicy.endSession() }
        let origin = "https://private.example"
        tab.park(url: URL(string: origin)!, .init())
        var policy = SitePolicy()
        policy.cookieBanners = .reject
        policy.javascript = false
        try await policy.save(origin, tab: tab)
        XCTAssertFalse(SitePolicy.read(origin, tab: tab).javascript)
        XCTAssertNil(SitePolicy.policies(tab.profileID)[origin])
        SitePolicy.endSession()
        XCTAssertTrue(SitePolicy.read(origin, tab: tab).javascript)
        XCTAssertNil(SitePolicy.read(origin, tab: tab).cookieBanners)
    }
}
