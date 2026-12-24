import Foundation

/// A message of the socket API that writes its own JSON text. An answer listing the workspaces was built as a `JSONValue`
/// and then encoded once more, value by value, by `JSONEncoder`, on the main thread (#1155); this writes the text in one
/// pass. A field added to a message has to be written here too (`JSONValueTextTests` checks). The same JSON as from that encoder without escaped slashes, but for the order of an
/// object's keys, open in both, and two control characters (`\u0008` and `\u000c` for `\b` and `\f`).
protocol JSONTextWritable {
    /// Throws for a number JSON has no text for (not finite), as `JSONEncoder` does.
    func write(to text: inout [UInt8]) throws
}

extension JSONValue: JSONTextWritable {
    func write(to text: inout [UInt8]) throws {
        switch self {
        case .null: text.append(contentsOf: "null".utf8)
        case .bool(let value): text.append(contentsOf: (value ? "true" : "false").utf8)
        case .number(let value): try Self.write(value, to: &text)
        case .string(let value): Self.write(value, to: &text)
        case .array(let values):
            text.append(UInt8(ascii: "["))
            var first = true
            for value in values {
                if !first { text.append(UInt8(ascii: ",")) }
                first = false
                try value.write(to: &text)
            }
            text.append(UInt8(ascii: "]"))
        case .object(let values):
            text.append(UInt8(ascii: "{"))
            var first = true
            for (key, value) in values {
                if !first { text.append(UInt8(ascii: ",")) }
                first = false
                Self.write(key, to: &text)
                text.append(UInt8(ascii: ":"))
                try value.write(to: &text)
            }
            text.append(UInt8(ascii: "}"))
        }
    }

    private static func write(_ value: Double, to text: inout [UInt8]) throws {
        guard value.isFinite else {
            throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "not a finite number"))
        }
        // Whole numbers without ".0": a client may read them as integers.
        if let whole = Int(exactly: value), abs(value) < 9_007_199_254_740_992, whole != 0 || value.sign == .plus {
            text.append(contentsOf: String(whole).utf8)
        } else {
            let description = value.description
            text.append(contentsOf: (description.hasSuffix(".0") ? description.dropLast(2) : description[...]).utf8)
        }
    }

    static func write(_ value: String, to text: inout [UInt8]) {
        text.append(UInt8(ascii: "\""))
        var value = value
        value.withUTF8 { bytes in
            var start = 0
            for index in bytes.indices {
                let byte = bytes[index]
                guard byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") else { continue }
                text.append(contentsOf: bytes[start..<index])
                start = index + 1
                text.append(UInt8(ascii: "\\"))
                switch byte {
                case 0x0A: text.append(UInt8(ascii: "n"))
                case 0x0D: text.append(UInt8(ascii: "r"))
                case 0x09: text.append(UInt8(ascii: "t"))
                case 0..<0x20:
                    let hex = Array("0123456789abcdef".utf8)
                    text.append(contentsOf: "u00".utf8)
                    text.append(hex[Int(byte >> 4)])
                    text.append(hex[Int(byte & 15)])
                default: text.append(byte)
                }
            }
            text.append(contentsOf: bytes[start...])
        }
        text.append(UInt8(ascii: "\""))
    }
}

extension RPCResponse: JSONTextWritable {
    func write(to text: inout [UInt8]) throws {
        text.append(contentsOf: "{\"id\":\(id)".utf8)
        if let result {
            text.append(contentsOf: ",\"result\":".utf8)
            try result.write(to: &text)
        }
        if let error {
            text.append(contentsOf: ",\"error\":{\"code\":\(error.code),\"message\":".utf8)
            JSONValue.write(error.message, to: &text)
            text.append(UInt8(ascii: "}"))
        }
        text.append(UInt8(ascii: "}"))
    }
}

extension RPCEvent: JSONTextWritable {
    func write(to text: inout [UInt8]) throws {
        text.append(contentsOf: "{\"event\":".utf8)
        JSONValue.write(event, to: &text)
        if let params {
            text.append(contentsOf: ",\"params\":".utf8)
            try params.write(to: &text)
        }
        text.append(UInt8(ascii: "}"))
    }
}
