import Foundation

/// Decodes a `Decodable` straight from a parsed `JSONValue`, with the result `JSONValue.decode` gets by encoding the
/// value to JSON and decoding that with a default `JSONDecoder` (#1165: `agent.report` arrives about once a second
/// per agent). Same rules as that decoder: no conversions between JSON types (a number is not a `Bool` or a `String`),
/// integers only from whole numbers in range, `Date` as its own `Decodable` (seconds since 2001), `Data` as Base64,
/// `URL` from a string, `decodeNil(forKey:)` failing for a missing key. Only for what that decoder would
/// decode with its default strategies.
public enum JSONValueDecoder {
    public static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        try Impl(value: value, codingPath: []).unbox(value, as: type)
    }

    fileprivate struct Impl: Decoder {
        let value: JSONValue
        let codingPath: [CodingKey]
        var userInfo: [CodingUserInfoKey: Any] { [:] }

        func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
            guard case .object(let object) = value else {
                throw Self.mismatch([String: JSONValue].self, value, codingPath)
            }
            return KeyedDecodingContainer(Keyed<Key>(object: object, codingPath: codingPath))
        }

        func unkeyedContainer() throws -> UnkeyedDecodingContainer {
            guard case .array(let array) = value else { throw Self.mismatch([JSONValue].self, value, codingPath) }
            return Unkeyed(array: array, codingPath: codingPath)
        }

        func singleValueContainer() throws -> SingleValueDecodingContainer {
            Single(value: value, codingPath: codingPath)
        }

        func unbox<T: Decodable>(_ value: JSONValue, as type: T.Type) throws -> T {
            if type == JSONValue.self { return value as! T }
            if type == Bool.self {
                guard case .bool(let bool) = value else { throw Self.mismatch(type, value, codingPath) }
                return bool as! T
            }
            if type == String.self {
                guard case .string(let string) = value else { throw Self.mismatch(type, value, codingPath) }
                return string as! T
            }
            if type == Double.self { return try number(value, type) as! T }
            if type == Float.self {
                let number = try number(value, type)
                guard Float(number).isFinite else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "not a Float"))
                }
                return Float(number) as! T
            }
            if type == Int.self { return try integer(value, Int.self) as! T }
            if type == Int64.self { return try integer(value, Int64.self) as! T }
            if type == Int32.self { return try integer(value, Int32.self) as! T }
            if type == Int16.self { return try integer(value, Int16.self) as! T }
            if type == Int8.self { return try integer(value, Int8.self) as! T }
            if type == UInt.self { return try integer(value, UInt.self) as! T }
            if type == UInt64.self { return try integer(value, UInt64.self) as! T }
            if type == UInt32.self { return try integer(value, UInt32.self) as! T }
            if type == UInt16.self { return try integer(value, UInt16.self) as! T }
            if type == UInt8.self { return try integer(value, UInt8.self) as! T }
            if type == Data.self {
                guard case .string(let string) = value else { throw Self.mismatch(type, value, codingPath) }
                guard let data = Data(base64Encoded: string) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "not Base64"))
                }
                return data as! T
            }
            if type == URL.self {
                guard case .string(let string) = value else { throw Self.mismatch(type, value, codingPath) }
                guard let url = URL(string: string) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "not a URL"))
                }
                return url as! T
            }
            return try T(from: Impl(value: value, codingPath: codingPath))
        }

        private func number(_ value: JSONValue, _ type: Any.Type) throws -> Double {
            guard case .number(let number) = value else { throw Self.mismatch(type, value, codingPath) }
            return number
        }

        private func integer<I: FixedWidthInteger>(_ value: JSONValue, _ type: I.Type) throws -> I {
            guard let integer = I(exactly: try number(value, type)) else {
                throw DecodingError.dataCorrupted(.init(codingPath: codingPath,
                                                        debugDescription: "number does not fit in \(type)"))
            }
            return integer
        }

        static func mismatch(_ type: Any.Type, _ value: JSONValue, _ path: [CodingKey]) -> DecodingError {
            if case .null = value {
                return .valueNotFound(type, .init(codingPath: path, debugDescription: "null"))
            }
            return .typeMismatch(type, .init(codingPath: path, debugDescription: "found \(value)"))
        }
    }

    private struct Keyed<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let object: [String: JSONValue]
        let codingPath: [CodingKey]

        var allKeys: [Key] { object.keys.compactMap { Key(stringValue: $0) } }
        func contains(_ key: Key) -> Bool { object[key.stringValue] != nil }

        private func value(_ key: Key) throws -> JSONValue {
            guard let value = object[key.stringValue] else {
                throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "no value"))
            }
            return value
        }

        func decodeNil(forKey key: Key) throws -> Bool { try value(key) == .null }

        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            let value = try value(key)
            return try Impl(value: value, codingPath: codingPath + [key]).unbox(value, as: type)
        }

        func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type,
                                                   forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
            try Impl(value: try value(key), codingPath: codingPath + [key]).container(keyedBy: type)
        }

        func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
            try Impl(value: try value(key), codingPath: codingPath + [key]).unkeyedContainer()
        }

        func superDecoder() throws -> Decoder {
            Impl(value: object["super"] ?? .null, codingPath: codingPath)
        }

        func superDecoder(forKey key: Key) throws -> Decoder {
            Impl(value: object[key.stringValue] ?? .null, codingPath: codingPath + [key])
        }
    }

    private struct Unkeyed: UnkeyedDecodingContainer {
        let array: [JSONValue]
        let codingPath: [CodingKey]
        var currentIndex = 0

        init(array: [JSONValue], codingPath: [CodingKey]) {
            self.array = array
            self.codingPath = codingPath
        }

        var count: Int? { array.count }
        var isAtEnd: Bool { currentIndex >= array.count }

        private func next(_ type: Any.Type) throws -> JSONValue {
            guard !isAtEnd else {
                throw DecodingError.valueNotFound(type, .init(codingPath: codingPath, debugDescription: "at end"))
            }
            return array[currentIndex]
        }

        private var path: [CodingKey] { codingPath + [IndexKey(intValue: currentIndex)] }

        mutating func decodeNil() throws -> Bool {
            guard try next(Never.self) == .null else { return false }
            currentIndex += 1
            return true
        }

        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
            let value = try next(type)
            let decoded = try Impl(value: value, codingPath: path).unbox(value, as: type)
            currentIndex += 1
            return decoded
        }

        mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws
            -> KeyedDecodingContainer<NestedKey> {
            let container = try Impl(value: try next(type), codingPath: path).container(keyedBy: type)
            currentIndex += 1
            return container
        }

        mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer {
            let container = try Impl(value: try next([JSONValue].self), codingPath: path).unkeyedContainer()
            currentIndex += 1
            return container
        }

        mutating func superDecoder() throws -> Decoder {
            let decoder = Impl(value: try next(JSONValue.self), codingPath: path)
            currentIndex += 1
            return decoder
        }
    }

    private struct Single: SingleValueDecodingContainer {
        let value: JSONValue
        let codingPath: [CodingKey]

        func decodeNil() -> Bool { value == .null }

        func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try Impl(value: value, codingPath: codingPath).unbox(value, as: type)
        }
    }

    private struct IndexKey: CodingKey {
        var stringValue: String { "Index \(intValue ?? 0)" }
        var intValue: Int?
        init(intValue: Int) { self.intValue = intValue }
        init?(stringValue: String) { nil }
    }
}
