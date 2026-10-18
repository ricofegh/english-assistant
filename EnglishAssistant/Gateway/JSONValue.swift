import Foundation

/// Minimal JSON tree for request bodies and schemas.
/// Objects keep their key order: for schema-constrained output the model writes fields in
/// schema order, so the order of properties changes what it "thinks about" first.
enum JSONValue: Codable, Equatable, Sendable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    struct Member: Equatable, Sendable {
        var key: String
        var value: JSONValue
    }

    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case members([Member])
    case null

    /// An object whose key order doesn't matter.
    static func object(_ dictionary: [String: JSONValue]) -> JSONValue {
        .members(dictionary.sorted { $0.key < $1.key }.map { Member(key: $0.key, value: $0.value) })
    }

    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    /// Dictionary literals keep the order they're written in.
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .members(elements.map { Member(key: $0.0, value: $0.1) })
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .members(let members):
            var c = encoder.container(keyedBy: MemberKey.self)
            for member in members { try c.encode(member.value, forKey: MemberKey(member.key)) }
        default:
            var c = encoder.singleValueContainer()
            switch self {
            case .string(let v): try c.encode(v)
            case .number(let v):
                if v == v.rounded(), abs(v) < 1e15 { try c.encode(Int(v)) } else { try c.encode(v) }
            case .bool(let v): try c.encode(v)
            case .array(let v): try c.encode(v)
            case .null: try c.encodeNil()
            case .members: break
            }
        }
    }

    /// Serialized JSON with object keys in their declared order. `JSONEncoder` doesn't keep key order.
    var jsonData: Data { Data(serialized.utf8) }

    var serialized: String {
        switch self {
        case .string(let v): return Self.quote(v)
        case .number(let v): return v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v)
        case .bool(let v): return v ? "true" : "false"
        case .null: return "null"
        case .array(let v): return "[" + v.map(\.serialized).joined(separator: ",") + "]"
        case .members(let v): return "{" + v.map { Self.quote($0.key) + ":" + $0.value.serialized }.joined(separator: ",") + "}"
        }
    }

    private static func quote(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    private struct MemberKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

enum LenientJSON {
    /// Decodes a model reply, tolerating ```json fences or prose around the object.
    static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        if let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(T.self, from: data) {
            return value
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let value = try? JSONDecoder().decode(T.self, from: data)
        else { throw GatewayError.badJSON(text) }
        return value
    }
}
