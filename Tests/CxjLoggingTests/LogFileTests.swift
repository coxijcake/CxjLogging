import CxjLogging
import Foundation
import Testing

private final class Sandbox: Sendable {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    deinit { try? FileManager.default.removeItem(at: root) }

    func file(
        _ stream: String = "app", session: LogSession = .init(),
        limit: Int = 5 * 1024 * 1024, count: Int = 3
    ) throws -> LogFile {
        try LogFile(configuration: LogFileConfiguration(
            directory: root, stream: stream, maximumSessions: count, maximumSessionBytes: limit
        ), session: session)
    }
}

private func parse(_ url: URL) throws -> [[String: Any]] {
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(text.hasSuffix("\n"))
    return try text.split(separator: "\n").map { line in
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
        return try #require(object as? [String: Any])
    }
}

@Test func immediateExportIncludesRedactedLogsAndSessionMetadata() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let session = LogSession(metadata: ["environment": "staging", "password": "do-not-export"])
    let file = try sandbox.file(session: session)
    let channel = CxjLogger(subsystem: "Demo", consoleEnabled: false, sinks: [file]).channel("camera")
    channel.info("Hello\nworld", fields: ["Authorization": "do-not-export", "value": 55])
    let exporter: any LogExporting = file
    let snapshot = try await exporter.export()
    defer { try? FileManager.default.removeItem(at: snapshot) }
    let rows = try parse(snapshot)
    try #require(rows.count == 2)
    #expect(rows[0]["type"] as? String == "session_start")
    #expect(rows[1]["message"] as? String == "Hello\nworld")
    #expect(rows[1]["session_id"] as? String == session.id.uuidString)
    let text = try String(contentsOf: snapshot, encoding: .utf8)
    #expect(text.contains("staging"))
    #expect(text.contains("[REDACTED]"))
    #expect(!text.contains("do-not-export"))
    channel.error("Second")
    try await file.flush()
    #expect(try parse(snapshot).count == 2)
}

@Test func streamsShareIdentityWithoutMixingOrLosingValueTypes() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let session = LogSession()
    let app = try sandbox.file(session: session)
    let events = try sandbox.file("analytics-example", session: session)
    app.record(type: "diagnostic", fields: [:])
    events.record(type: "event", fields: [
        "session_id": "invalid", "seq": 52, "type": "wrong", "name": "scan", "count": 3,
        "success": true, "time": 0.13, "value": .double(.nan), "props": .object(["user_id": "secret"])
    ])
    let url = try await events.export(sessionID: app.sessionID)
    defer { try? FileManager.default.removeItem(at: url) }
    let rows = try parse(url)
    try #require(rows.count == 2)
    let row = rows[1]
    #expect(row["seq"] as? Int == 1)
    #expect(row["session_id"] as? String == app.sessionID.uuidString)
    #expect(row["type"] as? String == "event")
    #expect(row["success"] as? Bool == true)
    #expect(row["count"] as? Int == 3)
    #expect(row["time"] as? Double == 0.13)
    #expect(row["value"] is NSNull)
    #expect((row["props"] as? [String: String])?["user_id"] == "[REDACTED]")
    try await app.clear()
    #expect(try await events.sessions() == [session.id])
}

@Test func concurrentProducersProduceOneOrderedSequence() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try sandbox.file()
    await withTaskGroup(of: Void.self) { group in
        for producer in 0..<8 {
            group.addTask {
                for index in 0..<100 {
                    file.record(type: "test", fields: ["item": .integer(producer * 100 + index)])
                }
            }
        }
    }
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    let rows = try parse(url).dropFirst()
    #expect(rows.compactMap { $0["seq"] as? Int } == Array(1...800))
    #expect(Set(rows.compactMap { $0["item"] as? Int }) == Set(0..<800))
}

@Test func limitsPreserveHeaderAndWholeUnicodeRecords() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try sandbox.file(limit: 1024)
    for i in 1...30 {
        file.record(type: "event", fields: ["text": .string(String(repeating: "❤️", count: 12)), "index": .integer(i)])
        if i.isMultiple(of: 5) { try await file.flush() }
    }
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try Data(contentsOf: url).count <= 1024)
    let rows = try parse(url)
    #expect(rows.first?["type"] as? String == "session_start")
    #expect(rows.last?["index"] as? Int == 30)
    #expect(rows.count < 31)
}

@Test func retentionSingleSessionClearAndReuse() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let sessions = (1...4).map { LogSession(startedAt: Date(timeIntervalSince1970: Double($0))) }
    for session in sessions.dropLast() {
        let file = try sandbox.file(session: session)
        file.record(type: "start", fields: [:])
        try await file.flush()
    }
    let file = try sandbox.file(session: sessions[3])
    file.record(type: "start", fields: [:])
    #expect(try await file.sessions() == sessions.dropFirst().map(\.id))
    let url = try await file.export(sessionID: sessions[1].id)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try parse(url).count == 2)
    let all = try await file.export()
    defer { try? FileManager.default.removeItem(at: all) }
    #expect(try parse(all).count == 6)
    await #expect(throws: LogFileError.sessionNotFound(sessions[0].id)) {
        try await file.export(sessionID: sessions[0].id)
    }
    file.record(type: "discard", fields: [:])
    try await file.clear()
    #expect(try await file.sessions().isEmpty)
    await #expect(throws: LogFileError.noSessions) { try await file.export() }
    file.record(type: "after_clear", fields: [:])
    let fresh = try await file.export()
    defer { try? FileManager.default.removeItem(at: fresh) }
    #expect(try parse(fresh).last?["type"] as? String == "after_clear")
}

@Test func storageFailureIsSurfacedAndTheBatchCanBeRetried() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try sandbox.file()
    try Data().write(to: sandbox.root)
    file.record(type: "retry", fields: [:])
    await #expect(throws: (any Error).self) { try await file.flush() }
    try FileManager.default.removeItem(at: sandbox.root)
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try parse(url).count == 2)
}

@Test func oversizedRecordProducesAMarkerInsteadOfInvalidJSON() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try sandbox.file(limit: 1024)
    file.record(type: "large", fields: ["message": .string(String(repeating: "a", count: 2048))])
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    let rows = try parse(url)
    #expect(rows.last?["type"] as? String == "dropped")
    #expect(rows.last?["count"] as? Int == 1)
    #expect(try Data(contentsOf: url).count <= 1024)
}

@Test func filePrivacyCoversEveryInputPath() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try LogFile(
        configuration: .init(directory: sandbox.root),
        session: LogSession(metadata: ["account": "private-value"]),
        privacy: LogPrivacy(additionalSensitiveKeys: ["account"]) {
            $0.replacingOccurrences(of: "private-message", with: "[hidden]")
        }
    )
    let logger = CxjLogger(subsystem: "test", consoleEnabled: false, sinks: [file])
    logger.channel("example").info("private-message", fields: ["account": "private-value"])
    file.record(type: "event", fields: ["account": "private-value"])
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(!text.contains("private-"))
    #expect(text.contains("[hidden]"))
}

@Test func exportedAndStoredMessagesMaskOnlyPrivateValues() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let file = try sandbox.file()
    let log = CxjLogger(subsystem: "test", consoleEnabled: false, sinks: [file]).channel("requests")
    let value = "never-write-this"
    log.notice("User \(value, privacy: .private), status \(200, privacy: .public), token \(value, privacy: .private)",
               fields: ["access_token": .string(value), "retries": 2])
    let snapshot = try await file.export()
    defer { try? FileManager.default.removeItem(at: snapshot) }
    let directory = sandbox.root.appending(component: "app")
    let current = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .first { $0.pathExtension == "jsonl" })
    for url in [current, snapshot] {
        let data = try String(contentsOf: url, encoding: .utf8)
        #expect(!data.contains(value))
        let entry = try #require(parse(url).last)
        #expect(entry["message"] as? String == "User [REDACTED], status 200, token [REDACTED]")
        let fields = try #require(entry["fields"] as? [String: Any])
        #expect(fields["access_token"] as? String == "[REDACTED]")
        #expect(fields["retries"] as? Int == 2)
    }
}

@Test func removingOneDefaultKeyAppliesToAllFileInputs() async throws {
    let sandbox = Sandbox()
    defer { withExtendedLifetime(sandbox) {} }
    let privacy = LogPrivacy(sensitiveKeys: LogPrivacy.defaultSensitiveKeys.subtracting(["refreshToken"]))
    let fields: LogFields = ["refresh_token": "fixture", "access_token": "masked-fixture"]
    let file = try LogFile(
        configuration: .init(directory: sandbox.root),
        session: LogSession(metadata: fields, includeSystemInfo: false),
        privacy: privacy
    )
    let logger = CxjLogger(subsystem: "test", consoleEnabled: false, privacy: privacy, sinks: [file])
    logger.channel("example").info("test", fields: fields)
    file.record(type: "event", fields: fields)
    let url = try await file.export()
    defer { try? FileManager.default.removeItem(at: url) }
    let rows = try parse(url)
    try #require(rows.count == 3)
    let metadata = try #require(rows[0]["metadata"] as? [String: Any])
    let logged = try #require(rows[1]["fields"] as? [String: Any])
    for values in [metadata, logged, rows[2]] {
        #expect(values["refresh_token"] as? String == "fixture")
        #expect(values["access_token"] as? String == "[REDACTED]")
    }
}
