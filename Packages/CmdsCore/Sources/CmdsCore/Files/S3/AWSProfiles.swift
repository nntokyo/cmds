import Foundation

/// The AWS CLI's profiles (#499 part 2): `~/.aws/config` and `~/.aws/credentials`, read when an S3 files pane connects,
/// so cmds stores no keys of its own. Supported: static keys (`aws_access_key_id`, `aws_secret_access_key`, optional
/// `aws_session_token`), `region`, and `endpoint_url` (also the nested `s3 =` keys `endpoint_url` and `addressing_style`) for
/// Cloudflare R2, MinIO and other S3-compatible services. SSO, `credential_process` and role assumption are not:
/// a profile using them is refused with a hint to export temporary keys into a profile.
public enum AWSProfiles {
    public struct Profile: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        public var description: String { "AWSProfile(\(name), \(endpoint.url.absoluteString))" }
        public var debugDescription: String { description }
        public var name: String
        public var credentials: S3Credentials
        public var region: String
        public var endpoint: S3Endpoint
    }

    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    /// `[section] key = value` (with indented sub-keys after `s3 =`), as the AWS CLI writes them. Section names:
    /// `default`, `profile NAME` (config) or `NAME` (credentials).
    static func parse(_ text: String) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        var section: String?
        var nested: String?
        for raw in text.components(separatedBy: .newlines) {
            let indented = raw.first == " " || raw.first == "\t"
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                nested = nil
                continue
            }
            guard let section, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if indented, let nested {
                result[section, default: [:]]["\(nested).\(key)"] = value
            } else if value.isEmpty {
                nested = key  // `s3 =` followed by indented keys
            } else {
                nested = nil
                result[section, default: [:]][key] = value
            }
        }
        return result
    }

    /// The names of the profiles that have keys, `default` first.
    public static func names(config: String, credentials: String) -> [String] {
        let creds = parse(credentials)
        let conf = parse(config)
        var names = Set(creds.filter { $0.value["aws_access_key_id"] != nil }.keys)
        for (section, values) in conf where values["aws_access_key_id"] != nil {
            names.insert(section.hasPrefix("profile ") ? String(section.dropFirst(8)) : section)
        }
        return names.sorted { $0 == "default" ? true : $1 == "default" ? false : $0 < $1 }
    }

    /// The profile `name` from the two files' contents.
    public static func profile(_ name: String, config: String, credentials: String) throws -> Profile {
        let conf = parse(config)
        let creds = parse(credentials)
        let configSection = conf[name == "default" ? "default" : "profile \(name)"] ?? [:]
        let merged = configSection.merging(creds[name] ?? [:]) { _, credential in credential }
        if merged.isEmpty { throw Problem(description: "no AWS profile named \(name) in ~/.aws/config or ~/.aws/credentials") }
        guard let key = merged["aws_access_key_id"], let secret = merged["aws_secret_access_key"],
              !key.isEmpty, !secret.isEmpty else {
            let kind = ["sso_session", "sso_start_url", "credential_process", "role_arn", "source_profile"]
                .first { merged[$0] != nil }
            throw Problem(description: kind.map {
                "the AWS profile \(name) uses \($0), which cmds does not support: put access keys in a profile (aws configure)"
            } ?? "the AWS profile \(name) has no aws_access_key_id and aws_secret_access_key")
        }
        let region = merged["region"] ?? "us-east-1"
        let custom = merged["s3.endpoint_url"] ?? merged["endpoint_url"]
        let pathStyle = merged["s3.addressing_style"].map { $0 == "path" } ?? (custom != nil)
        let endpointText = custom ?? "https://s3.\(region).amazonaws.com"
        let endpoint: S3Endpoint
        do {
            endpoint = try S3Endpoint.validated(endpointText, region: region, pathStyle: pathStyle)
        } catch {
            throw Problem(description: "the AWS profile \(name): \(error)")
        }
        return Profile(name: name, credentials: S3Credentials(accessKeyID: key, secretAccessKey: secret,
                                                              sessionToken: merged["aws_session_token"]),
                       region: region, endpoint: endpoint)
    }

    /// Reads the files in `home` (`AWS_CONFIG_FILE` / `AWS_SHARED_CREDENTIALS_FILE` when set).
    public static func load(_ name: String, home: String = NSHomeDirectory(),
                            environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Profile {
        let config = environment["AWS_CONFIG_FILE"] ?? (home as NSString).appendingPathComponent(".aws/config")
        let credentials = environment["AWS_SHARED_CREDENTIALS_FILE"]
            ?? (home as NSString).appendingPathComponent(".aws/credentials")
        return try profile(name, config: (try? String(contentsOfFile: config, encoding: .utf8)) ?? "",
                           credentials: (try? String(contentsOfFile: credentials, encoding: .utf8)) ?? "")
    }
}
