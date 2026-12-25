import AppKit
import CmdsCore
import WebKit

/// A page in the shared browser data on a site signed in there (`SharedSignIn`: X, Amazon, GitHub, Google, note…):
/// every workspace uses that sign-in, so an agent could act as another workspace's account. The pane says so once per
/// site, offers its workspace's own profile, and `browser.get_url` / page actions return it as `warning`.
extension BrowserPane {
    /// Tests only (`debug.shared_signin_site`): a local site treated like X or Amazon. Always empty in release builds.
    nonisolated(unsafe) static var testSites: [SharedSignIn.Site] = []

    func checkSharedSignIn() {
        guard let url = webView.url, let site = SharedSignIn.site(forHost: url.host, extra: Self.testSites) else {
            sharedSignIn = nil
            signedOutSite = nil
            return
        }
        let own = profile
        let store = webView.configuration.websiteDataStore
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            MainActor.assumeIsolated {
                guard let self, self.profile == own, SharedSignIn.site(forHost: self.webView.url?.host, extra: Self.testSites) == site else { return }
                let signedIn = SharedSignIn.isSignedIn(site, cookies: cookies.map { (name: $0.name, domain: $0.domain) })
                self.sharedSignIn = signedIn && own == nil ? site.name : nil
                self.signedOutSite = signedIn ? nil : site.name
                if !signedIn { self.offerSignedInProfile(for: site) }
                guard signedIn, own == nil, self.sharedSignInWarned.insert(site.name).inserted else { return }
                let move = self.onUseWorkspaceProfile
                self.showNotice(.sharedSignIn(site: site.name, canMove: move != nil), onMove: move)
            }
        }
    }

    /// The page's site is signed out in this pane's profile, but signed in in another one open since the launch: the person
    /// is told which, once per site, and can move the pane there (#1314). Agents never learn it (`sharedSignInWarning`): a
    /// page's text could make one act with another account.
    private func offerSignedInProfile(for site: SharedSignIn.Site) {
        let own = profile
        guard !signedOutWarned.contains(site.name) else { return }
        let others = BrowserProfiles.openStores(withShared: true)
            .map { (name: $0.id.flatMap(BrowserProfiles.name(ofStore:)), id: $0.id, store: $0.store) }
            .filter { $0.name != own && ($0.id == nil || $0.name != nil) && !BrowserProfiles.isRemoving($0.name) }
            .sorted { ($0.name ?? "") < ($1.name ?? "") }
        Task { @MainActor [weak self] in
            for other in others {
                let cookies = await other.store.httpCookieStore.allCookies()
                guard SharedSignIn.isSignedIn(site, cookies: cookies.map { (name: $0.name, domain: $0.domain) }) else { continue }
                guard let self, self.profile == own, self.signedOutSite == site.name, self.signedOutWarned.insert(site.name).inserted else { return }
                self.showNotice(.signedInElsewhere(site: site.name, profile: other.name), onMove: { [weak self] in
                    // Renamed or removed since: nothing to move to, and never a new, empty profile.
                    guard other.id == nil || other.id.flatMap(BrowserProfiles.name(ofStore:)) == other.name else { return }
                    self?.setProfile(other.name)
                })
                return
            }
        }
    }

    /// What an agent is told (`warning` in `browser.get_url` and page actions).
    var sharedSignInWarning: String? {
        if let signedOutSite {
            return "\(signedOutSite) seems to be signed out in this pane's login profile. If the task needs an account, do not switch "
                + "the profile yourself: ask the user which login profile to use."
        }
        return sharedSignIn.map {
            "This page uses the shared browser sign-ins, where \($0) is signed in for every workspace (maybe as another workspace's account). "
                + "Check the account before acting, or use a login profile of your own (browser_profile)."
        }
    }
}
