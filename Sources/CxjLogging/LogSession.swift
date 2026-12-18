import Foundation
import Darwin

/// Create once per launch and pass to every file stream that should share a timeline.
public struct LogSession: Sendable {
    public let id: UUID
    public let startedAt: Date
    public let metadata: LogFields

    public init(
        id: UUID = UUID(), startedAt: Date = .now,
        metadata: LogFields = [:], includeSystemInfo: Bool = true
    ) {
        self.id = id
        self.startedAt = startedAt
        var info = includeSystemInfo ? Self.systemInfo : [:]
        info.merge(metadata) { _, value in value }
        self.metadata = info
    }

    private static var systemInfo: LogFields {
        let bundle = Bundle.main
        var data: LogFields = ["os": .string(ProcessInfo.processInfo.operatingSystemVersionString)]
        if let identifier = bundle.bundleIdentifier { data["bundle"] = .string(identifier) }
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            data["version"] = .string(version)
        }
        if let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            data["build"] = .string(build)
        }
        var system = utsname()
        if uname(&system) == 0 {
            data["machine"] = .string(withUnsafeBytes(of: system.machine) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            })
        }
        return data
    }
}

public enum LogFileError: Error, Equatable, Sendable {
    case invalidConfiguration
    case headerTooLarge
    case noSessions
    case sessionNotFound(UUID)
}

public struct LogFileConfiguration: Sendable {
    public let directory: URL
    public let stream: String
    public let maximumSessions: Int
    public let maximumSessionBytes: Int
    public let maximumPendingRecords: Int
    public let maximumPendingBytes: Int

    public init(
        directory: URL = URL.applicationSupportDirectory.appending(path: "CxjLogging"),
        stream: String = "app",
        maximumSessions: Int = 3,
        maximumSessionBytes: Int = 5 * 1_024 * 1_024,
        maximumPendingRecords: Int = 2_000,
        maximumPendingBytes: Int = 1_024 * 1_024
    ) throws {
        guard directory.isFileURL, !stream.isEmpty, stream.utf8.count <= 80,
              stream.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              maximumSessions > 0, maximumSessionBytes >= 1024,
              maximumPendingRecords > 0, maximumPendingBytes > 0 else {
            throw LogFileError.invalidConfiguration
        }
        self.directory = directory
        self.stream = stream
        self.maximumSessions = maximumSessions
        self.maximumSessionBytes = maximumSessionBytes
        self.maximumPendingRecords = maximumPendingRecords
        self.maximumPendingBytes = maximumPendingBytes
    }
}

public protocol LogExporting: Sendable {
    func export(sessionID: UUID?) async throws -> URL
}

extension LogExporting {
    public func export() async throws -> URL { try await export(sessionID: nil) }
}
