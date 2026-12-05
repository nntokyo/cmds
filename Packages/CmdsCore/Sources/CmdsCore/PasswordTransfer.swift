import Foundation

/// One sign-in of the password manager's import and export (Settings › Browser › Passwords…): the site, user name and
/// password, and a title for people (a CSV's `name`).
public struct PasswordRecord: Equatable, Sendable {
    public var site: PasswordSite
    public var username: String
    public var password: String

    public init(site: PasswordSite, username: String, password: String) {
        self.site = site
        self.username = username
        self.password = password
    }
}

/// Reading and writing the password CSV files other browsers and password managers export: Chrome and Edge
/// (`name,url,username,password,note`), Safari (`Title,URL,Username,Password,Notes,OTPAuth`), Firefox (`url,username,
/// password,…`), Bitwarden (`login_uri,login_username,login_password`) and 1Password (`Title,Url,Username,Password`).
/// Columns are found by their header, in any order and case. Rows for sites passwords are never kept for (http on the
/// internet, app links, no URL) are counted as skipped. The text is never logged.
public enum PasswordCSV {
    public struct Parsed: Equatable, Sendable {
        public var records: [PasswordRecord]
        /// Rows without a usable site or password.
        public var skipped: Int
        /// Rows after `maxRows`, not read.
        public var truncated: Int = 0
    }

    public enum Problem: Error, Equatable, Sendable {
        /// No URL or no password column in the header.
        case notAPasswordFile
    }

    /// The largest file read (a list of thousands of sign-ins is well under it).
    public static let maxBytes = 8 * 1024 * 1024
    /// The most rows imported from one file.
    public static let maxRows = 10_000

    private static let urlColumns = ["url", "login_uri", "website", "web site", "login url", "uri"]
    private static let userColumns = ["username", "login_username", "user name", "login", "email", "login name"]
    private static let passwordColumns = ["password", "login_password"]

    public static func parse(_ text: String) throws -> Parsed {
        var rows = table(text)
        guard !rows.isEmpty else { throw Problem.notAPasswordFile }
        let header = rows.removeFirst().map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func column(_ names: [String]) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard let url = column(urlColumns), let password = column(passwordColumns) else { throw Problem.notAPasswordFile }
        let user = column(userColumns)
        var records: [PasswordRecord] = []
        var index: [String: Int] = [:]
        var skipped = 0
        let filled = rows.filter { !($0.count == 1 && $0[0].isEmpty) }
        for row in filled.prefix(maxRows) {
            func field(_ index: Int?) -> String { index.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
            let raw = field(url).trimmingCharacters(in: .whitespaces)
            let secret = field(password)
            let name = field(user).trimmingCharacters(in: .whitespaces)
            guard let site = PasswordSite(url: URL(string: raw)), !secret.isEmpty,
                  CapturedPassword(site: site, username: name, password: secret) != nil else {
                skipped += 1
                continue
            }
            // The same site and user name twice: the later row wins, as an import into a browser does.
            let key = site.origin + "\n" + name
            let record = PasswordRecord(site: site, username: name, password: secret)
            if let at = index[key] {
                records[at] = record
            } else {
                index[key] = records.count
                records.append(record)
            }
        }
        return Parsed(records: records, skipped: skipped, truncated: max(0, filled.count - maxRows))
    }

    /// Chrome's format, which Chrome, Edge, Safari, Firefox and most password managers import.
    public static func export(_ records: [PasswordRecord]) -> String {
        var lines = ["name,url,username,password,note"]
        for record in records {
            lines.append([record.site.display, record.site.origin + "/", record.username, record.password, ""]
                .map(quoted).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A field quoted when it has a comma, quote or line break. Values are written unchanged (a password that starts
    /// with `=` stays one), so the file imports elsewhere as it was; it is not meant to be opened in a spreadsheet.
    static func quoted(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// RFC 4180 rows: quoted fields may hold commas, quotes (doubled) and line breaks; CRLF or LF line ends; a BOM at
    /// the start is dropped.
    static func table(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        // Swift treats "\r\n" as one Character; split it so both line ends look the same.
        chars = chars.flatMap { $0 == "\r\n" ? ["\n"] : [$0] }
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if quoted {
                if char == "\"" {
                    if index + 1 < chars.count, chars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(char)
                }
            } else {
                switch char {
                case "\"": quoted = true
                case ",":
                    row.append(field)
                    field = ""
                case "\n", "\r":
                    row.append(field)
                    rows.append(row)
                    row = []
                    field = ""
                default: field.append(char)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

/// Strong passwords for the password manager's Add and Edit: three groups of six letters and digits joined by hyphens
/// (`abcdef-ghij2k-Lmnopq`, about 71 bits), with at least one capital and one digit, as Safari suggests them; from the
/// system's secure random generator.
public enum PasswordGenerator {
    private static let lower = Array("abcdefghijkmnopqrstuvwxyz")  // no l: it reads like 1 and I
    private static let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")   // no I or O
    private static let digits = Array("23456789")                  // no 0 or 1

    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return make(using: &generator)
    }

    static func make<G: RandomNumberGenerator>(using generator: inout G) -> String {
        var chars = (0..<18).map { _ in lower.randomElement(using: &generator)! }
        // A capital and a digit at two different random places.
        let capital = Int.random(in: 0..<18, using: &generator)
        var digit = Int.random(in: 0..<17, using: &generator)
        if digit >= capital { digit += 1 }
        chars[capital] = upper.randomElement(using: &generator)!
        chars[digit] = digits.randomElement(using: &generator)!
        return [chars[0..<6], chars[6..<12], chars[12..<18]].map { String($0) }.joined(separator: "-")
    }
}
