import Foundation
import WebKit
import CmdsCore

/// The data stores of login profiles (`BrowserProfile`): one persistent `WKWebsiteDataStore` per profile
/// (`BrowserProfileCatalog`: the identifier of the name it was created with, so a profile finds its sign-ins again
/// after a relaunch even if the list is lost, unless it was renamed). `browser-profiles.json` in cmds' support folder
/// lists the names (as older versions read it); `browser-profile-stores.json` keeps the stores of renamed profiles.
/// Panes without a profile use `WKWebsiteDataStore.default()`.
@MainActor
enum BrowserProfiles {
    static var fileURL: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("browser-profiles.json") }
    static var storesFileURL: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("browser-profile-stores.json") }

    /// The profiles created, read once.
    private static var catalog: BrowserProfileCatalog = load()
    private static var stores: [String: WKWebsiteDataStore] = [:]

    static var names: [String] { catalog.names }

    /// The data store of `name` (listed from then on), or the default one for nil.
    static func store(for name: String?) -> WKWebsiteDataStore {
        guard let name else { return .default() }
        let known = catalog.contains(name)
        let identifier = catalog.store(for: name)
        if !known { save() }
        if let store = stores[name] { return store }
        let store = WKWebsiteDataStore(forIdentifier: identifier)
        stores[name] = store
        return store
    }

    /// Lists a new profile without opening its store; false when the name is taken.
    @discardableResult
    static func create(_ name: String) -> Bool {
        guard !catalog.contains(name) else { return false }
        _ = catalog.store(for: name)
        save()
        return true
    }

    /// Gives the profile `old` the name `new`, keeping its sign-ins (the caller moves the panes and workspaces that
    /// use it).
    static func rename(_ old: String, to new: String) throws {
        try catalog.rename(old, to: new)
        if let store = stores.removeValue(forKey: old) { stores[new] = store }
        save()
    }

    /// Deletes `name`'s cookies and storage, then forgets it (the caller makes sure no pane uses it). When WebKit
    /// refuses (a web view of the profile is still alive), the profile stays listed and the error is thrown.
    static func remove(_ name: String) async throws {
        guard catalog.contains(name) else { throw RPCError.notFound("no profile named \"\(name)\"") }
        let identifier = catalog.store(for: name)
        stores[name] = nil
        // A pane closed just before keeps the store busy in WebKit's network process for a moment: try for a few
        // seconds before giving up.
        var attempt = 0
        while true {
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
                guard catalog.contains(name) else { throw RPCError.notFound("no profile named \"\(name)\"") }
            }
        }
        catalog.remove(name)
        save()
    }

    // MARK: - Website data (Login Profiles › Website Data…)

    /// A site's data in a profile: cookies, storage, caches, as WebKit groups them (by registrable domain).
    struct SiteData: Hashable {
        let name: String
        let types: Set<String>
    }

    /// The sites with data in `profile` (nil: the shared data), sorted by name.
    static func sites(in profile: String?) async -> [SiteData] {
        let store = store(for: profile)
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return records.map { SiteData(name: $0.displayName, types: $0.dataTypes) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Deletes every kind of data of `sites` (their names) in `profile`: their sign-ins there end.
    static func removeData(of sites: Set<String>, in profile: String?) async {
        let store = store(for: profile)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types).filter { sites.contains($0.displayName) }
        guard !records.isEmpty else { return }
        await store.removeData(ofTypes: types, for: records)
    }

    // MARK: - Files

    private static func load() -> BrowserProfileCatalog {
        let names: [String] = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
            .map { $0.compactMap { (try? BrowserProfile.validated($0)) ?? nil } } ?? []
        let overrides: [String: UUID] = (try? Data(contentsOf: storesFileURL))
            .flatMap { try? JSONDecoder().decode([String: UUID].self, from: $0) } ?? [:]
        return BrowserProfileCatalog(names: names, overrides: overrides)
    }

    private static func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(names).write(to: fileURL, options: .atomic)
            let overrides = catalog.overrides
            if overrides.isEmpty {
                try? FileManager.default.removeItem(at: storesFileURL)
            } else {
                try encoder.encode(overrides).write(to: storesFileURL, options: .atomic)
            }
        } catch {
            NSLog("cmds: could not save browser profiles: \(error)")
        }
    }
}
