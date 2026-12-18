import Foundation
import Synchronization

struct PendingLog: Sendable {
    let timestamp: Date
    let type: String
    let fields: LogFields
    let sequence: Int
    let size: Int
}

/// Only the writer actor drains this queue. Producers never wait for disk I/O or JSON encoding.
final class LogBuffer: Sendable {
    struct Batch: Sendable {
        var entries: ArraySlice<PendingLog> = []
        var bytes = 0
        var dropped = 0
    }

    private struct State {
        var sequence = 0
        var pending = Batch()
    }

    private let state = Mutex(State())
    private let config: LogFileConfiguration

    init(_ config: LogFileConfiguration) { self.config = config }

    func append(timestamp: Date, type: String, fields: LogFields) {
        let size = 128 + type.utf8.count + LogValue.object(fields).estimatedBytes
        state.withLock { state in
            state.sequence += 1
            guard size <= config.maximumPendingBytes else {
                state.pending.dropped += 1
                return
            }
            while state.pending.entries.count >= config.maximumPendingRecords ||
                    state.pending.bytes > config.maximumPendingBytes - size {
                state.pending.bytes -= state.pending.entries.removeFirst().size
                state.pending.dropped += 1
            }
            // A slice can retain evicted elements while the writer is blocked.
            if state.pending.entries.startIndex >= max(1, state.pending.entries.count) {
                state.pending.entries = Array(state.pending.entries)[...]
            }
            state.pending.entries.append(
                PendingLog(timestamp: timestamp, type: type, fields: fields, sequence: state.sequence, size: size)
            )
            state.pending.bytes += size
        }
    }

    func drain() -> Batch {
        state.withLock { state in
            defer { state.pending = Batch() }
            return state.pending
        }
    }
}

private extension LogValue {
    var estimatedBytes: Int {
        switch self {
        case .string(let value): value.utf8.count + 2
        case .array(let array): array.reduce(2) { $0 + 1 + $1.estimatedBytes }
        case .object(let fields): fields.reduce(2) { $0 + $1.key.utf8.count + 4 + $1.value.estimatedBytes }
        default: 16
        }
    }
}
