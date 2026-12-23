import Foundation

/// Turns an `Encodable` straight into a `JSONValue`, with the result of encoding it with a default `JSONEncoder` and
/// decoding that text again (#1223: API results went both ways on the main thread). Same rules as that encoder: numbers
/// as doubles (one that is not finite is an error), `Date` as its own `Encodable` (seconds since 2001), `Data` as
/// Base64, `URL` as a string, a value that encodes nothing as an empty object (an error at the top).
/// The counterpart of `JSONValueDecoder`.
public enum JSONValueEncoder {
    public static func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        guard let result = try json(value, path: []) else {
            throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "did not encode any values"))
        }
        return result
    }

    /// nil: the value encoded nothing.
    private static func json<T: Encodable>(_ value: T, path: [CodingKey]) throws -> JSONValue? {
        if T.self == String.self { return .string(value as! String) }
        if T.self == Bool.self { return .bool(value as! Bool) }
        if T.self == Double.self { return try number(value as! Double, path) }
        if T.self == Int.self { return .number(Double(value as! Int)) }
        if T.self == JSONValue.self { return try finite(value as! JSONValue, path) }
        if T.self == Data.self { return .string((value as! Data).base64EncodedString()) }
        if T.self == URL.self { return .string((value as! URL).absoluteString) }
        if T.self == Decimal.self { return try number(Double((value as! Decimal).description) ?? .nan, path) }
        let box = Box()
        try value.encode(to: Impl(box: box, codingPath: path))
        return box.value
    }

    private static func number(_ value: Double, _ path: [CodingKey]) throws -> JSONValue {
        guard value.isFinite else {
            throw EncodingError.invalidValue(value, .init(codingPath: path, debugDescription: "not a finite number"))
        }
        return .number(value)
    }

    /// The text of a `Float` is the shortest that gives it back, and is read as a `Double`: 0.1, not 0.10000000149.
    private static func number(_ value: Float, _ path: [CodingKey]) throws -> JSONValue {
        try number(value.isFinite ? Double(value.description) ?? Double(value) : .nan, path)
    }

    private static func finite(_ value: JSONValue, _ path: [CodingKey]) throws -> JSONValue {
        switch value {
        case .null, .bool, .string: break
        case .number(let number): _ = try Self.number(number, path)
        case .array(let array): for item in array { _ = try finite(item, path) }
        case .object(let object): for item in object.values { _ = try finite(item, path) }
        }
        return value
    }

    /// What one value has encoded so far. A class: nested containers go on writing into it.
    private final class Box {
        enum Item {
            case value(JSONValue)
            case box(Box)
            var value: JSONValue {
                switch self {
                case .value(let value): return value
                case .box(let box): return box.value ?? .object([:])
                }
            }
        }
        var single: JSONValue?
        var object: [String: Item]?
        var array: [Item]?

        var value: JSONValue? {
            if let single { return single }
            if let object { return .object(object.mapValues(\.value)) }
            if let array { return .array(array.map(\.value)) }
            return nil
        }
    }

    private struct Impl: Encoder {
        let box: Box
        let codingPath: [CodingKey]
        var userInfo: [CodingUserInfoKey: Any] { [:] }

        func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
            if box.object == nil { box.object = [:] }
            return KeyedEncodingContainer(Keyed<Key>(box: box, codingPath: codingPath))
        }

        func unkeyedContainer() -> UnkeyedEncodingContainer {
            if box.array == nil { box.array = [] }
            return Unkeyed(box: box, codingPath: codingPath)
        }

        func singleValueContainer() -> SingleValueEncodingContainer { Single(box: box, codingPath: codingPath) }
    }

    private struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let box: Box
        let codingPath: [CodingKey]

        private func set(_ value: JSONValue, _ key: Key) { box.object?[key.stringValue] = .value(value) }
        /// Asked for again under the same key, a nested container goes on where it was.
        private func add(_ key: CodingKey) -> Box {
            if case .box(let box)? = box.object?[key.stringValue] { return box }
            let new = Box()
            box.object?[key.stringValue] = .box(new)
            return new
        }

        mutating func encodeNil(forKey key: Key) { set(.null, key) }
        // The numbers one by one are only a shorter way than the generic `encode` below.
        mutating func encode(_ value: Bool, forKey key: Key) { set(.bool(value), key) }
        mutating func encode(_ value: String, forKey key: Key) { set(.string(value), key) }
        mutating func encode(_ value: Double, forKey key: Key) throws { set(try number(value, codingPath + [key]), key) }
        mutating func encode(_ value: Float, forKey key: Key) throws { set(try number(value, codingPath + [key]), key) }
        mutating func encode(_ value: Int, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: Int8, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: Int16, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: Int32, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: Int64, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: UInt, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: UInt8, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: UInt16, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: UInt32, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode(_ value: UInt64, forKey key: Key) { set(.number(Double(value)), key) }
        mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
            set(try json(value, path: codingPath + [key]) ?? .object([:]), key)
        }

        mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type,
                                                            forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
            Impl(box: add(key), codingPath: codingPath + [key]).container(keyedBy: type)
        }

        mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
            Impl(box: add(key), codingPath: codingPath + [key]).unkeyedContainer()
        }

        mutating func superEncoder() -> Encoder {
            let key = NameKey(stringValue: "super")
            return Impl(box: add(key), codingPath: codingPath + [key])
        }

        mutating func superEncoder(forKey key: Key) -> Encoder { Impl(box: add(key), codingPath: codingPath + [key]) }
    }

    private struct Unkeyed: UnkeyedEncodingContainer {
        let box: Box
        let codingPath: [CodingKey]
        var count: Int { box.array?.count ?? 0 }

        private var path: [CodingKey] { codingPath + [NameKey(intValue: count)] }
        private func add(_ value: JSONValue) { box.array?.append(.value(value)) }
        private func addBox() -> Box {
            let new = Box()
            box.array?.append(.box(new))
            return new
        }

        mutating func encodeNil() { add(.null) }
        mutating func encode<T: Encodable>(_ value: T) throws { add(try json(value, path: path) ?? .object([:])) }

        mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
            let path = path
            return Impl(box: addBox(), codingPath: path).container(keyedBy: type)
        }

        mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
            let path = path
            return Impl(box: addBox(), codingPath: path).unkeyedContainer()
        }

        mutating func superEncoder() -> Encoder {
            let path = path
            return Impl(box: addBox(), codingPath: path)
        }
    }

    /// The standard number types encode themselves through here.
    private struct Single: SingleValueEncodingContainer {
        let box: Box
        let codingPath: [CodingKey]

        mutating func encodeNil() { box.single = .null }
        mutating func encode(_ value: Bool) { box.single = .bool(value) }
        mutating func encode(_ value: String) { box.single = .string(value) }
        mutating func encode(_ value: Double) throws { box.single = try number(value, codingPath) }
        mutating func encode(_ value: Float) throws { box.single = try number(value, codingPath) }
        mutating func encode(_ value: Int) { box.single = .number(Double(value)) }
        mutating func encode(_ value: Int8) { box.single = .number(Double(value)) }
        mutating func encode(_ value: Int16) { box.single = .number(Double(value)) }
        mutating func encode(_ value: Int32) { box.single = .number(Double(value)) }
        mutating func encode(_ value: Int64) { box.single = .number(Double(value)) }
        mutating func encode(_ value: UInt) { box.single = .number(Double(value)) }
        mutating func encode(_ value: UInt8) { box.single = .number(Double(value)) }
        mutating func encode(_ value: UInt16) { box.single = .number(Double(value)) }
        mutating func encode(_ value: UInt32) { box.single = .number(Double(value)) }
        mutating func encode(_ value: UInt64) { box.single = .number(Double(value)) }
        mutating func encode<T: Encodable>(_ value: T) throws { box.single = try json(value, path: codingPath) ?? .object([:]) }
    }

    /// The text of an index is made only when an error shows it.
    private struct NameKey: CodingKey {
        private var name: String?
        var intValue: Int?
        var stringValue: String { name ?? "Index \(intValue ?? 0)" }
        init(stringValue: String) { name = stringValue }
        init(intValue: Int) { self.intValue = intValue }
    }
}
