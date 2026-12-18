import Foundation
import OSLog

/// Own one instance per (directory, stream). Keep it alive for the lifetime of the launch.
public final class LogFile: LogSink, LogExporting, Sendable {
    public let sessionID: UUID
    private let privacy: LogPrivacy
    private let buffer: LogBuffer
    private let store: LogStore
    private let signal: AsyncStream<Void>.Continuation
    private let worker: Task<Void, Never>

    public init(
        configuration: LogFileConfiguration,
        session: LogSession = .init(),
        privacy: LogPrivacy = .init()
    ) throws {
        sessionID = session.id
        self.privacy = privacy
        let buffer = LogBuffer(configuration)
        self.buffer = buffer
        let store = try LogStore(config: configuration, session: session, privacy: privacy, buffer: buffer)
        self.store = store
        let stream = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        signal = stream.continuation
        worker = Task.detached(priority: .utility) {
            for await _ in stream.stream {
                do {
                    try await store.flush()
                } catch {
                    // Avoid sending failures to the same sink.
                    Logger(subsystem: "CxjLogging", category: "storage").error("Could not write log file: \(error)")
                }
            }
        }
    }

    deinit {
        // Finish the stream so the worker can drain the last queued signal.
        signal.finish()
    }

    public func record(_ entry: LogEntry) {
        enqueue(type: "log", timestamp: entry.timestamp, fields: [
            "level": .string(String(describing: entry.level)), "subsystem": .string(entry.subsystem),
            "category": .string(entry.category), "message": .string(privacy.message(entry.message)),
            "fields": .object(privacy.filter(entry.fields)), "file": .string(entry.fileID),
            "function": .string(entry.function), "line": .integer(Int(clamping: entry.line))
        ])
    }

    /// Structured events use the same session, queue, rotation and export as application logs.
    public func record(type: String, fields: LogFields, timestamp: Date = .now) {
        enqueue(type: type, timestamp: timestamp, fields: privacy.filter(fields))
    }

    private func enqueue(type: String, timestamp: Date, fields: LogFields) {
        buffer.append(timestamp: timestamp, type: type, fields: fields)
        signal.yield(())
    }

    public func flush() async throws { try await store.flush() }
    public func sessions() async throws -> [UUID] { try await store.sessions() }
    public func export(sessionID: UUID?) async throws -> URL { try await store.export(sessionID: sessionID) }
    public func clear() async throws { try await store.clear() }
}
