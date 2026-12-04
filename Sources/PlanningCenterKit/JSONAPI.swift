import Foundation

/// Any JSON value (Planning Center attributes vary by resource).
public enum JSONValue: Decodable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), null, array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        default: return nil
        }
    }
    public var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
}

/// One JSON:API resource ({type, id, attributes, relationships}).
public struct APIResource: Decodable, Sendable {
    public struct Ref: Decodable, Hashable, Sendable { public var type: String; public var id: String }
    public struct Relationship: Decodable, Sendable {
        public var refs: [Ref]
        enum CodingKeys: String, CodingKey { case data }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let one = try? c.decodeIfPresent(Ref.self, forKey: .data) { refs = [one] }
            else if let many = try? c.decodeIfPresent([Ref].self, forKey: .data) { refs = many }
            else { refs = [] }
        }
    }

    public var type: String
    public var id: String
    public var attributes: [String: JSONValue]
    public var relationships: [String: Relationship]

    enum CodingKeys: String, CodingKey { case type, id, attributes, relationships }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        attributes = try c.decodeIfPresent([String: JSONValue].self, forKey: .attributes) ?? [:]
        relationships = try c.decodeIfPresent([String: Relationship].self, forKey: .relationships) ?? [:]
    }

    public subscript(_ key: String) -> JSONValue? { attributes[key].flatMap { $0 == .null ? nil : $0 } }
    public func string(_ key: String) -> String? { self[key]?.string }
    /// The id of a to-one relationship.
    public func related(_ name: String) -> String? { relationships[name]?.refs.first?.id }
}

/// A JSON:API response: data (one or many), included resources and the next page.
public struct APIDocument: Decodable, Sendable {
    public var data: [APIResource]
    public var included: [APIResource]
    public var next: URL?

    enum CodingKeys: String, CodingKey { case data, included, links }
    struct Links: Decodable { var next: String? }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let many = try? c.decode([APIResource].self, forKey: .data) { data = many }
        else if let one = try? c.decode(APIResource.self, forKey: .data) { data = [one] }
        else { data = [] }
        included = try c.decodeIfPresent([APIResource].self, forKey: .included) ?? []
        next = (try? c.decodeIfPresent(Links.self, forKey: .links))??.next.flatMap(URL.init(string:))
    }

    /// An included resource by type and id.
    public func included(_ type: String, _ id: String?) -> APIResource? {
        guard let id else { return nil }
        return included.first { $0.type == type && $0.id == id }
    }
}
