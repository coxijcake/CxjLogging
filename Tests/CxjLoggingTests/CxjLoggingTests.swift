import Foundation
import Synchronization
import Testing
@testable import CxjLogging

private final class Collector: LogSink {
    private let storage = Mutex<[LogEntry]>([])
    var entries: [LogEntry] { storage.withLock { $0 } }
    func record(_ entry: LogEntry) { storage.withLock { $0.append(entry) } }
}

@Test func levelsAreLazyAndCaptureTheCallSite() throws {
    let sink = Collector()
    let channel = CxjLogger(subsystem: "test", minimumLevel: .warning, consoleEnabled: false, sinks: [sink])
        .channel("database")
    var evaluations = 0
    func text() -> String { evaluations += 1; return "test" }
    channel.trace(text())
    channel.debug(text())
    channel.info(text())
    channel.notice(text())
    let line = #line + 1
    channel.warning(text())
    channel.error(text())
    channel.fault(text())
    #expect(evaluations == 3)
    #expect(sink.entries.map(\.level) == [.warning, .error, .fault])
    let entry = try #require(sink.entries.first)
    #expect(entry.line == line)
    #expect(entry.fileID.hasSuffix("CxjLoggingTests.swift"))
    #expect(entry.function.contains("levelsAreLazy"))
    #expect(entry.category == "database")
    #expect(entry.subsystem == "test")
    CxjLogger(subsystem: "noop", consoleEnabled: false).channel("noop").error(text())
    #expect(evaluations == 3)
}

@Test func filtersNestedFieldsBeforeSendingToSinks() throws {
    let collector = Collector()
    let privacy = LogPrivacy(additionalSensitiveKeys: ["weight"]) {
        $0.replacingOccurrences(of: "sensitive", with: "***")
    }
    let logger = CxjLogger(subsystem: "app", consoleEnabled: false, privacy: privacy, sinks: [collector])
    logger.channel("camera").info("sensitive", fields: [
        "access_token": "private", "WEIGHT": 80,
        "nested": .array([.object(["Api-Key": "private", "safe": "sensitive"])]), "manual": .redacted
    ])
    let entry = try #require(collector.entries.first)
    #expect(entry.message == "***")
    #expect(entry.fields == [
        "access_token": .redacted, "WEIGHT": .redacted,
        "nested": .array([.object(["Api-Key": .redacted, "safe": "***"])]), "manual": .redacted
    ])
}

@Test func errorLoggingExcludesNSErrorUserInfo() throws {
    let sink = Collector()
    let logger = CxjLogger(subsystem: "example", consoleEnabled: false, sinks: [sink])
    logger.channel("network").error(NSError(domain: "network", code: 404, userInfo: [
        NSLocalizedDescriptionKey: "sensitive"
    ]))
    let entry = try #require(sink.entries.first)
    #expect(!entry.message.contains("sensitive"))
    #expect(entry.fields == ["error_domain": "network", "error_code": 404])
}

@Test func rejectsUnsafeStreamsAndLimits() {
    for name in ["", ".", "..", "/foo", "a/b", "one:two"] {
        #expect(throws: LogFileError.invalidConfiguration) { try LogFileConfiguration(stream: name) }
    }
    #expect(throws: LogFileError.invalidConfiguration) { try LogFileConfiguration(maximumSessions: 0) }
    #expect(throws: LogFileError.invalidConfiguration) { try LogFileConfiguration(maximumSessionBytes: 12) }
    #expect(throws: LogFileError.headerTooLarge) {
        try LogFile(configuration: LogFileConfiguration(maximumSessionBytes: 1024),
                    session: LogSession(metadata: ["oversize": .string(String(repeating: "a", count: 800))]))
    }
}

@Test func boundedBufferKeepsNewestRecords() throws {
    let buffer = LogBuffer(try LogFileConfiguration(maximumPendingRecords: 2, maximumPendingBytes: 1024))
    for _ in 1...4 { buffer.append(timestamp: .now, type: "event", fields: [:]) }
    buffer.append(timestamp: .now, type: "event", fields: ["value": .string(String(repeating: "a", count: 2048))])
    let batch = buffer.drain()
    #expect(batch.entries.map(\.sequence) == [3, 4])
    #expect(batch.dropped == 3)
    #expect(buffer.drain().entries.isEmpty)
}

@Test func interpolationRedactsBeforeSanitizationAndSinkDelivery() throws {
    let sink = Collector()
    let privacy = LogPrivacy { text in
        #expect(!text.contains("secret-value"))
        return text.replacingOccurrences(of: "example.com", with: "host")
    }
    let log = CxjLogger(subsystem: "test", consoleEnabled: false, privacy: privacy, sinks: [sink]).channel("request")
    let token = "secret-value"
    let host = "example.com"
    let line = #line + 1
    log.info("🔒 \(token, privacy: .private) at \(host, privacy: .public) #\(42)", fields: ["user_id": .string(token)])
    let entry = try #require(sink.entries.first)
    #expect(entry.message == "🔒 [REDACTED] at host #42")
    #expect(entry.fields["user_id"] == .redacted)
    #expect(entry.line == line)
    #expect(entry.function.contains("interpolationRedacts"))
    #expect(entry.fileID.hasSuffix("CxjLoggingTests.swift"))
}

@Test func privateExpressionsAreNeverEvaluatedAndDisabledMessagesStayLazy() {
    var evaluations = 0
    func value() -> Int { evaluations += 1; return 123 }
    let sink = Collector()
    let log = CxjLogger(subsystem: "test", minimumLevel: .info, consoleEnabled: false, sinks: [sink]).channel("test")
    log.debug("Hidden \(value(), privacy: .public)", fields: ["counter": .integer(value())])
    log.info("Private \(value(), privacy: .private)")
    #expect(evaluations == 0)
    log.info("Public \(value(), privacy: .public)")
    #expect(evaluations == 1)
    #expect(sink.entries.map(\.message) == ["Private [REDACTED]", "Public 123"])
}

@Test func everyLevelSupportsPrivateMessagesAndOrdinaryStrings() {
    let sink = Collector()
    let log = CxjLogger(subsystem: "test", minimumLevel: .trace, consoleEnabled: false, sinks: [sink]).channel("test")
    let id = UUID()
    let message: LogMessage = "id=\(id, privacy: .private)"
    log.trace(message)
    log.debug(message)
    log.info(message)
    log.notice(message)
    log.warning(message)
    log.error(message)
    log.fault(message)
    #expect(sink.entries.map(\.level) == LogLevel.allCases)
    #expect(sink.entries.allSatisfy { $0.message == "id=[REDACTED]" })
    log.log(.notice, "\(id, privacy: .private)/\(true, privacy: .public)")
    let ordinary = "prebuilt \(12)"
    log.info(ordinary)
    log.info("regular \(12)")
    #expect(sink.entries.suffix(3).map(\.message) == ["[REDACTED]/true", "prebuilt 12", "regular 12"])
}

@Test func customSensitiveKeysReplaceDefaultsBeforeAddingExtraKeys() {
    let policy = LogPrivacy(sensitiveKeys: ["accountID"], additionalSensitiveKeys: ["address"])
    let fields: LogFields = [
        "refresh_token": "fixture",
        "nested": .array([.object(["account-id": 1, "ADDRESS": "fixture"])])
    ]
    #expect(policy.filter(fields) == [
        "refresh_token": "fixture",
        "nested": .array([.object(["account-id": .redacted, "ADDRESS": .redacted])])
    ])
    #expect(LogPrivacy().filter(fields)["refresh_token"] == .redacted)
}

@Test func emptySensitiveKeysPreserveExplicitPrivacyAndSanitization() throws {
    let collector = Collector()
    let privacy = LogPrivacy(sensitiveKeys: []) { $0.replacingOccurrences(of: "raw", with: "clean") }
    let log = CxjLogger(subsystem: "test", consoleEnabled: false, privacy: privacy, sinks: [collector]).channel("test")
    let id = "fixture"
    log.info("id=\(id, privacy: .private)", fields: ["user_id": "raw", "token": .redacted])
    let entry = try #require(collector.entries.first)
    #expect(entry.message == "id=[REDACTED]")
    #expect(entry.fields == ["user_id": "clean", "token": .redacted])
}
