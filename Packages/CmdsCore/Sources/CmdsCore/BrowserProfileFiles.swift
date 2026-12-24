import Foundation

/// The files of the login profiles: `browser-profile-stores.json` (`stores`: every name's WebKit data store, written
/// first) and `browser-profiles.json` (`names`: the names, as older versions read them). A damaged file is moved aside
/// and kept (`StoredFile`), one that cannot be read stays as it is and is not saved over (#1306): the data of a renamed
/// profile is found only through the first file.
public struct BrowserProfileFiles {
    public let stores: URL
    public let names: URL
    public private(set) var catalog = BrowserProfileCatalog()
    /// What was wrong with a file, for the log.
    public private(set) var problems: [String] = []
    private var blocked: Set<URL> = []
    /// Whether the stores can be saved. If not, `catalog` is only a guess from the names, and a change to a profile
    /// could reach the data of another one.
    public var canSaveStores: Bool { !blocked.contains(stores) }

    /// Reads both files.
    public init(stores: URL, names: URL, now: Date = Date()) {
        self.stores = stores
        self.names = names
        let map = load([String: UUID].self, stores, now) ?? [:]
        let listed = load([String].self, names, now) ?? []
        catalog = BrowserProfileCatalog(map: map.filter { (try? BrowserProfile.validated($0.key)) == $0.key },
                                        names: listed.compactMap { (try? BrowserProfile.validated($0)) ?? nil })
    }

    private mutating func load<Value: Decodable>(_ type: Value.Type, _ url: URL, _ now: Date) -> Value? {
        switch StoredFile.load(type, from: url, now: now) {
        case .missing: return nil
        case .loaded(let value): return value
        case .unreadable(let error, .success(let moved)):
            problems.append("\(url.lastPathComponent) is damaged, kept as \(moved.lastPathComponent): \(error)")
        case .unreadable(let error, .failure):
            problems.append("\(url.lastPathComponent) cannot be read and is left as it is, changes are not saved: \(error)")
            blocked.insert(url)
        }
        return nil
    }

    /// Writes `catalog`, but not over a file that could not be read.
    public func save(_ catalog: BrowserProfileCatalog) throws {
        try FileManager.default.createDirectory(at: stores.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // The stores first: they decide which data a name uses.
        if !blocked.contains(stores) { try encoder.encode(catalog.stores).write(to: stores, options: .atomic) }
        if !blocked.contains(names) { try encoder.encode(catalog.names).write(to: names, options: .atomic) }
    }
}
