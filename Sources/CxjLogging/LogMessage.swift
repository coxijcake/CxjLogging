/// A log message whose private interpolations are replaced before they reach any output.
public struct LogMessage: ExpressibleByStringInterpolation, Sendable {
    public enum Privacy: Sendable {
        case `private`
        case `public`
    }

    let text: String

    public init(stringLiteral value: String) {
        text = value
    }

    public init(stringInterpolation: StringInterpolation) {
        text = stringInterpolation.text
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var text = ""

        public init(literalCapacity: Int, interpolationCount: Int) {
            text.reserveCapacity(literalCapacity)
        }

        public mutating func appendLiteral(_ literal: String) {
            text += literal
        }

        public mutating func appendInterpolation<Value>(
            _ value: @autoclosure () throws -> Value, privacy: Privacy = .public
        ) rethrows {
            switch privacy {
            case .private: text += LogPrivacy.redaction
            case .public: text += String(describing: try value())
            }
        }
    }
}

// Keep the String overloads for prebuilt strings and Swift's standard interpolation formats.
// Forward the sanitized text lazily so disabled levels skip interpolation and field evaluation.
public extension LogChannel {
    func log(
        _ level: LogLevel, _ message: @autoclosure () -> LogMessage,
        fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(level, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func trace(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.trace, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func debug(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.debug, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func info(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.info, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func notice(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.notice, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func warning(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.warning, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func error(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.error, message().text, fields: fields(), file: file, function: function, line: line)
    }

    func fault(
        _ message: @autoclosure () -> LogMessage, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.fault, message().text, fields: fields(), file: file, function: function, line: line)
    }
}
