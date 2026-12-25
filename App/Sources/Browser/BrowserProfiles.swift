import Foundation
import WebKit
import CmdsCore

/// The data stores of login profiles (`BrowserProfile`): one persistent `WKWebsiteDataStore` per profile
/// (`BrowserProfileCatalog`: the identifier of the name it was created with, so a profile finds its sign-ins again
/// after a relaunch even if the list is lost, unless it was renamed). `browser-profile-stores.json` in cmds' support
/// folder maps every name to its store and is written first; `browser-profiles.json` lists the names as older versions
/// read them (`BrowserProfileFiles`: a damaged file is kept). Panes without a profile use `WKWebsiteDataStore.default()`.
@MainActor
enum BrowserProfiles {
    static var fileURL: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("browser-profiles.json") }
    static var storesFileURL: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("browser-profile-stores.json") }

    /// The two files, read once; what was wrong with them goes to the log.
    private static let files: BrowserProfileFiles = {
        let files = BrowserProfileFiles(stores: storesFileURL, names: fileURL)
        for problem in files.problems { NSLog("%@", "cmds: login profiles: \(problem)") }
        return files
    }()
    /// The profiles created.
    private static var catalog: BrowserProfileCatalog = files.catalog
    private static var stores: [String: WKWebsiteDataStore] = [:]

    static var names: [String] { catalog.names }

    /// Profiles being removed: no pane may move to one meanwhile (`isRemoving`).
    private static var removing: Set<String> = []

    static func isRemoving(_ name: String?) -> Bool { name.map { removing.contains($0) } ?? false }

    /// The store identifier of a listed profile (nil: not listed), without listing it.
    static func storeID(of name: String) -> UUID? { catalog.stores[name] }

    /// The stores of temporary data (`BrowserProfile.isTemporary`), in memory only. The web views keep them: with the last
    /// one the data goes. Never in `stores`, so its sign-ins are neither carried over a restart nor offered elsewhere.
    private final class WeakStore {
        weak var store: WKWebsiteDataStore?
        init(_ store: WKWebsiteDataStore) { self.store = store }
    }
    private static var temporaryStores: [String: WeakStore] = [:]

    private static func temporaryStore(_ name: String) -> WKWebsiteDataStore {
        if let store = temporaryStores[name]?.store { return store }
        temporaryStores = temporaryStores.filter { $0.value.store != nil }
        let store = WKWebsiteDataStore.nonPersistent()
        temporaryStores[name] = WeakStore(store)
        return store
    }

    /// The data store of `name` (listed from then on, unless temporary), or the default one for nil.
    static func store(for name: String?) -> WKWebsiteDataStore {
        guard let name else {
            usesSharedStore = true
            return .default()
        }
        if BrowserProfile.isTemporary(name) { return temporaryStore(name) }
        let known = catalog.contains(name)
        let identifier = catalog.store(for: name)
        if !known { save() }
        if let store = stores[name] { return store }
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        stores[name] = store
        return store
    }

    /// Whether a pane used the shared data since the launch.
    private static var usesSharedStore = false

    /// The stores in use since the launch, by identifier (nil: the shared data): only these can hold undated cookies.
    static func openStores(withShared: Bool) -> [(id: UUID?, store: WKWebsiteDataStore)] {
        let profiles: [(id: UUID?, store: WKWebsiteDataStore)] = stores.compactMap { name, store in
            catalog.stores[name].map { ($0, store) }
        }
        return withShared && usesSharedStore ? [(nil, .default())] + profiles : profiles
    }

    static func name(ofStore id: UUID) -> String? { catalog.stores.first { $0.value == id }?.key }

    /// The store of a listed profile (nil: the shared data); nil when no profile has it any more.
    static func openStore(withID id: UUID?) -> WKWebsiteDataStore? {
        guard let id else { return store(for: nil) }
        return name(ofStore: id).map { store(for: $0) }
    }

    /// Lists a new profile without opening its store; false when the name is taken.
    @discardableResult
    static func create(_ name: String) -> Bool {
        guard !BrowserProfile.isTemporary(name), !catalog.contains(name) else { return false }
        _ = catalog.store(for: name)
        save()
        return true
    }

    /// Gives the profile `old` the name `new`, keeping its sign-ins (the caller moves the panes and workspaces that
    /// use it).
    static func rename(_ old: String, to new: String) throws {
        try checkStoresAreKnown()
        try catalog.rename(old, to: new)
        if let store = stores.removeValue(forKey: old) { stores[new] = store }
        save()
    }

    /// Deletes `name`'s cookies and storage, then forgets it. `unused` says whether no pane uses it; it is asked
    /// before each attempt, and no pane can move to the profile meanwhile (`isRemoving`). When WebKit refuses (a web
    /// view of the profile is still alive), the profile stays listed and the error is thrown.
    static func remove(_ name: String, unused: () -> Bool) async throws {
        await SessionCookies.shared.ready()
        try checkStoresAreKnown()
        guard let identifier = catalog.stores[name] else { throw RPCError.notFound("no profile named \"\(name)\"") }
        guard removing.insert(name).inserted else { throw RPCError.invalidParams("profile \"\(name)\" is being removed") }
        defer { removing.remove(name) }
        // WebKit's class method below does not start WebKit: before any store or web view exists in this run, its answer
        // has no main run loop to go to and the app ends (#1325). Any store starts it.
        _ = WKWebsiteDataStore.default()
        // A pane closed just before keeps the store busy in WebKit's network process for a moment: try for a few
        // seconds before giving up. Each try checks that the name still means the same store and nothing uses it.
        var attempt = 0
        while true {
            guard catalog.stores[name] == identifier else { throw RPCError.notFound("profile \"\(name)\" changed meanwhile") }
            guard unused() else { throw RPCError.invalidParams("profile \"\(name)\" is in use") }
            stores[name] = nil
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: identifier)
                break
            } catch {
                attempt += 1
                guard attempt < 10 else {
                    throw RPCError(code: 500, message: "could not delete profile \"\(name)\" (\(error)); try again once its "
                                   + "pages have closed")
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        if catalog.stores[name] == identifier { catalog.remove(name) }
        save()
    }

    // MARK: - Website data (Login Profiles › Website Data…)

    /// A site's data in a profile: cookies, storage, caches, as WebKit groups them (by registrable domain).
    struct SiteData: Hashable {
        let name: String
        let types: Set<String>
    }

    /// The data store of a Website Data sheet: the shared data (nil), or the profile's store as it was when the sheet
    /// opened (`storeID`). Nil when the name no longer means that store (renamed or removed meanwhile): never a new,
    /// empty profile made by asking.
    static func existingStore(_ profile: String?, storeID: UUID?) -> WKWebsiteDataStore? {
        guard let profile else { return .default() }
        guard let storeID, catalog.stores[profile] == storeID else { return nil }
        return store(for: profile)
    }

    /// The sites with data in `store`, sorted by name.
    static func sites(in store: WKWebsiteDataStore) async -> [SiteData] {
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return records.map { SiteData(name: $0.displayName, types: $0.dataTypes) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Deletes every kind of data of `sites` (their names) in `store`: their sign-ins there end.
    static func removeData(of sites: Set<String>, in store: WKWebsiteDataStore) async {
        await SessionCookies.shared.ready()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types).filter { sites.contains($0.displayName) }
        guard !records.isEmpty else { return }
        await store.removeData(ofTypes: types, for: records)
    }

    // MARK: - Files

    /// The list could not be read (#1306): which data belongs to which name is not known, so none is moved or deleted.
    private static func checkStoresAreKnown() throws {
        guard !files.canSaveStores else { return }
        throw RPCError(code: 500, message: "the list of login profiles (\(storesFileURL.lastPathComponent)) cannot be read; "
                       + "profiles cannot be renamed or removed now")
    }

    private static func save() {
        do {
            try files.save(catalog)
        } catch {
            NSLog("cmds: could not save browser profiles: \(error)")
        }
    }
}
