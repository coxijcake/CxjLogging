import Foundation

/// All filesystem changes, including export and clear, are serialized here.
actor LogStore {
    private let config: LogFileConfiguration
    private let buffer: LogBuffer
    private let directory: URL
    private let current: URL
    private let id: String
    private let header: Data
    private let files = FileManager.default
    private var prepared = false
    private var retry: LogBuffer.Batch?

    init(config: LogFileConfiguration, session: LogSession, privacy: LogPrivacy, buffer: LogBuffer) throws {
        self.config = config
        self.buffer = buffer
        directory = config.directory.appending(component: config.stream, directoryHint: .isDirectory)
        id = session.id.uuidString
        let date = Self.timestamp(session.startedAt)
        let prefix = date.replacingOccurrences(of: ":", with: "-")
        current = directory.appending(component: "session-\(prefix)-\(id).jsonl")
        header = try Self.line([
            "type": "session_start", "session_id": .string(id), "ts": .string(date),
            "stream": .string(config.stream), "metadata": .object(privacy.filter(session.metadata))
        ])
        guard header.count <= config.maximumSessionBytes / 2 else { throw LogFileError.headerTooLarge }
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt))
    }

    private static func line(_ fields: LogFields) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(fields)
        data.append(10)
        return data
    }

    func flush() throws {
        if let retry {
            try write(retry)
            self.retry = nil
        }
        let batch = buffer.drain()
        guard !batch.entries.isEmpty || batch.dropped > 0 else { return }
        do {
            try write(batch)
        } catch {
            // Retain at most one failed batch. Later calls retry it before draining new records.
            retry = batch
            throw error
        }
    }

    private func write(_ batch: LogBuffer.Batch) throws {
        try prepare()
        var data = Data()
        var dropped = batch.dropped
        let capacity = config.maximumSessionBytes - header.count
        for record in batch.entries {
            var fields = record.fields
            fields["session_id"] = .string(id)
            fields["type"] = .string(record.type)
            fields["ts"] = .string(Self.timestamp(record.timestamp))
            fields["seq"] = .integer(record.sequence)
            let line = try Self.line(fields)
            if line.count > capacity {
                dropped += 1
            } else {
                data.append(line)
            }
        }
        if dropped > 0 {
            data.append(try Self.line(["type": "dropped", "count": .integer(dropped), "session_id": .string(id)]))
        }
        try append(data, capacity: capacity)
    }

    private func prepare() throws {
        guard !prepared else { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var location = directory
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try location.setResourceValues(attributes)
        let existing = try sessionFiles().filter { $0 != current }
        for old in existing.dropLast(config.maximumSessions - 1) {
            try files.removeItem(at: old)
        }
        if !files.fileExists(atPath: current.path) {
            try header.write(to: current, options: .atomic)
        }
        prepared = true
    }

    private func append(_ data: Data, capacity: Int) throws {
        do {
            let handle = try FileHandle(forWritingTo: current)
            defer { try? handle.close() }
            // URL resource values may still contain the size from before the previous write.
            let offset = try handle.seekToEnd()
            if data.count <= capacity, offset <= UInt64(config.maximumSessionBytes - data.count) {
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    try? handle.truncate(atOffset: offset)
                    throw error
                }
                return
            }
        }

        // Retain a suffix of complete records. Leave 20% headroom unless the last record needs it.
        var body = Data((try Data(contentsOf: current)).dropFirst(header.count))
        body.append(data)
        let target = capacity - capacity / 5
        let lastStart = body.dropLast().lastIndex(of: 10).map { $0 + 1 } ?? 0
        let cut = max(0, body.count - target)
        let nextStart = cut == 0 ? 0 : (body[(cut - 1)...].firstIndex(of: 10) ?? body.endIndex) + 1
        var result = header
        result.append(body[min(nextStart, lastStart)...])
        try result.write(to: current, options: .atomic)
    }

    private func sessionFiles() throws -> [URL] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("session-") && Self.sessionID($0) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func sessionID(_ url: URL) -> UUID? {
        guard url.pathExtension == "jsonl" else { return nil }
        return UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.suffix(36)))
    }

    func sessions() throws -> [UUID] {
        try flush()
        return try sessionFiles().compactMap(Self.sessionID)
    }

    func export(sessionID: UUID?) throws -> URL {
        try Task.checkCancellation()
        try flush()
        let sources = try sessionFiles().filter { sessionID == nil || Self.sessionID($0) == sessionID }
        guard !sources.isEmpty else {
            if let sessionID { throw LogFileError.sessionNotFound(sessionID) }
            throw LogFileError.noSessions
        }
        let output = files.temporaryDirectory.appending(component: "\(config.stream)-\(UUID().uuidString).jsonl")
        try Data().write(to: output, options: .withoutOverwriting)
        do {
            let file = try FileHandle(forWritingTo: output)
            defer { try? file.close() }
            for source in sources {
                try Task.checkCancellation()
                try file.write(contentsOf: Data(contentsOf: source))
            }
            try Task.checkCancellation()
            return output
        } catch {
            try? files.removeItem(at: output)
            throw error
        }
    }

    func clear() throws {
        _ = buffer.drain()
        retry = nil
        prepared = false
        for file in try sessionFiles() { try files.removeItem(at: file) }
    }
}
