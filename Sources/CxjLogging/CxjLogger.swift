import Foundation
import OSLog

public enum LogLevel: Int, Sendable, CaseIterable, Comparable {
    case trace, debug, info, notice, warning, error, fault

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    fileprivate var systemLevel: OSLogType {
        switch self {
        case .trace, .debug: .debug
        case .info: .info
        case .notice, .warning: .default
        case .error: .error
        case .fault: .fault
        }
    }
}

/// A sanitized snapshot. Sinks can receive entries concurrently from arbitrary threads.
public struct LogEntry: Sendable {
    public let timestamp: Date
    public let level: LogLevel
    public let subsystem: String
    public let category: String
    public let message: String
    public let fields: LogFields
    public let fileID: String
    public let function: String
    public let line: UInt
}

public protocol LogSink: Sendable {
    /// Return promptly. Schedule any slow work outside this call.
    func record(_ entry: LogEntry)
}

public protocol Logging: Sendable {
    func channel(_ category: String) -> LogChannel
}

public struct CxjLogger: Logging {
    let subsystem: String
    let minimumLevel: LogLevel
    let consoleEnabled: Bool
    let sinks: [any LogSink]
    let privacy: LogPrivacy

    public init(
        subsystem: String,
        minimumLevel: LogLevel = .info,
        consoleEnabled: Bool = true,
        privacy: LogPrivacy = .init(),
        sinks: [any LogSink] = []
    ) {
        self.subsystem = subsystem
        self.minimumLevel = minimumLevel
        self.consoleEnabled = consoleEnabled
        self.privacy = privacy
        self.sinks = sinks
    }

    public func channel(_ category: String) -> LogChannel {
        LogChannel(
            logger: self, category: category,
            console: consoleEnabled ? Logger(subsystem: subsystem, category: category) : nil
        )
    }
}

public struct LogChannel: Sendable {
    fileprivate let logger: CxjLogger
    fileprivate let category: String
    fileprivate let console: Logger?

    public func log(
        _ level: LogLevel, _ message: @autoclosure () -> String,
        fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        guard level >= logger.minimumLevel, console != nil || !logger.sinks.isEmpty else { return }
        let text = logger.privacy.message(message())
        console?.log(level: level.systemLevel, "[\(String(describing: level), privacy: .public)] \(text, privacy: .public)")
        guard !logger.sinks.isEmpty else { return }
        let entry = LogEntry(
            timestamp: .now, level: level, subsystem: logger.subsystem, category: category,
            message: text, fields: logger.privacy.filter(fields()),
            fileID: file, function: function, line: line
        )
        for sink in logger.sinks { sink.record(entry) }
    }

    /// Avoid persisting localized descriptions, URLs and NSError.userInfo by default.
    public func error(
        _ error: any Error, file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.error, "\(type(of: error)) (code \((error as NSError).code))",
            fields: ["error_domain": .string((error as NSError).domain), "error_code": .integer((error as NSError).code)],
            file: file, function: function, line: line)
    }

    public func trace(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.trace, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func debug(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.debug, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func info(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.info, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func notice(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.notice, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func warning(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.warning, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func error(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.error, message(), fields: fields(), file: file, function: function, line: line)
    }

    public func fault(
        _ message: @autoclosure () -> String, fields: @autoclosure () -> LogFields = [:],
        file: String = #fileID, function: String = #function, line: UInt = #line
    ) {
        log(.fault, message(), fields: fields(), file: file, function: function, line: line)
    }
}
