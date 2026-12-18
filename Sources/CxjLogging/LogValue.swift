import Foundation

/// A JSON value. Use explicit cases for variables and literals for constants.
public enum LogValue: Sendable, Equatable, Encodable {
    case string(String)
    case integer(Int)
    case double(Double)
    case bool(Bool)
    case array([LogValue])
    case object([String: LogValue])
    case null
    case redacted

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .double(let value) where value.isFinite: try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .object(let values): try container.encode(values)
        case .redacted: try container.encode(LogPrivacy.redaction)
        case .null, .double: try container.encodeNil()
        }
    }
}

extension LogValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .integer(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

public typealias LogFields = [String: LogValue]

/// Applied before handing data to any destination. Keep secrets out of free-form text.
public struct LogPrivacy: Sendable {
    static let redaction = "[REDACTED]"

    /// Default field names, before normalization. Copy this set to customize a policy.
    public static let defaultSensitiveKeys: Set<String> = [
        "authorization", "password", "passcode", "secret", "clientSecret", "token",
        "accessToken", "refreshToken", "idToken", "apiKey", "cookie", "setCookie", "email", "userID"
    ]

    private let sensitiveKeys: Set<String>
    private let sanitize: @Sendable (String) -> String

    /// Passing `sensitiveKeys` replaces the defaults. An empty set disables the base list.
    /// `additionalSensitiveKeys` extends whichever base list you choose.
    public init(
        sensitiveKeys: Set<String> = LogPrivacy.defaultSensitiveKeys,
        additionalSensitiveKeys: Set<String> = [],
        sanitizeText: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.sensitiveKeys = Set(sensitiveKeys.union(additionalSensitiveKeys).map(Self.normalize))
        sanitize = sanitizeText
    }

    private static func normalize(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    func message(_ text: String) -> String { sanitize(text) }

    func filter(_ fields: LogFields) -> LogFields {
        fields.reduce(into: [:]) { output, pair in
            output[pair.key] = sensitiveKeys.contains(Self.normalize(pair.key)) ? .redacted : filter(pair.value)
        }
    }

    private func filter(_ value: LogValue) -> LogValue {
        switch value {
        case .string(let text): .string(sanitize(text))
        case .array(let items): .array(items.map(filter))
        case .object(let fields): .object(filter(fields))
        default: value
        }
    }
}
