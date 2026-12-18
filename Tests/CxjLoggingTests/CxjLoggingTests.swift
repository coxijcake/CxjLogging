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
