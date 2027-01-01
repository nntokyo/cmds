import CryptoKit
import Foundation

/// What a mail pane keeps on the Mac (#1444): the lists of folders and the mails that were opened. The server has the original;
/// everything here can be thrown away. Only its owner can read it. Not for the main thread; one user at a time.
public struct MailCache: Sendable {
    public struct List: Codable, Equatable, Sendable {
        public var uidValidity: UInt32?
        /// By UID, oldest first.
        public var entries: [MailEntry]
        /// The folder was read in full, or its newest part only.
        public var isComplete: Bool

        public init(uidValidity: UInt32?, entries: [MailEntry], isComplete: Bool) {
            self.uidValidity = uidValidity
            self.entries = entries
            self.isComplete = isComplete
        }
    }

    let folder: URL
    let limit: Int

    /// `support`: cmds' support folder. `limit`: bytes of mails for the account, the ones opened longest ago go first.
    public init(support: URL, account: MailAccount.ID, limit: Int = 500 * 1024 * 1024) {
        folder = support.appendingPathComponent("mail-cache", isDirectory: true).appendingPathComponent(account.uuidString, isDirectory: true)
        self.limit = limit
    }

    public func list(of mailbox: MailFolder) -> List? {
        (try? Data(contentsOf: place(mailbox).appendingPathComponent("list.json"))).flatMap { try? JSONDecoder().decode(List.self, from: $0) }
    }

    /// Numbered anew by the server (another UIDVALIDITY): the mails kept under the old numbers go.
    public func keep(_ list: List, of mailbox: MailFolder) throws {
        let place = place(mailbox)
        if let old = self.list(of: mailbox), old.uidValidity != list.uidValidity { try? FileManager.default.removeItem(at: place) }
        try make(place)
        try PrivateFile.write(JSONEncoder().encode(list), to: place.appendingPathComponent("list.json"))
    }

    /// Reading it makes it the newest.
    public func mail(_ uid: UInt32, of mailbox: MailFolder) -> Data? {
        let file = place(mailbox).appendingPathComponent("\(uid).eml")
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    public func keep(_ mail: Data, _ uid: UInt32, of mailbox: MailFolder) throws {
        // One that fills the cache alone would push out all others.
        guard mail.count <= limit / 4 else { return }
        let place = place(mailbox)
        try make(place)
        try PrivateFile.write(mail, to: place.appendingPathComponent("\(uid).eml"))
        prune()
    }

    public func forget(_ uids: [UInt32], of mailbox: MailFolder) {
        for uid in uids { try? FileManager.default.removeItem(at: place(mailbox).appendingPathComponent("\(uid).eml")) }
    }

    /// The account was removed.
    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// Down to nine tenths, so that not every mail prunes.
    private func prune() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        var mails: [(url: URL, size: Int, date: Date)] = []
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) ?? .init()
        where url.pathExtension == "eml" {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            mails.append((url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        var total = mails.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for mail in mails.sorted(by: { $0.date < $1.date }) where total > limit / 10 * 9 {
            if (try? FileManager.default.removeItem(at: mail.url)) != nil { total -= mail.size }
        }
    }

    /// A folder's name can hold anything, also `/` and `..`.
    private func place(_ mailbox: MailFolder) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(mailbox.raw.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    private func make(_ place: URL) throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
