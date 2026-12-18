# CxjLogging

CxjLogging sends categorized messages to Apple’s unified logging system and optionally saves structured JSON Lines files on the device. Share a session across an app and its Swift packages, limit disk usage per stream, and export a snapshot for debugging.

**Requirements** · Swift 6.2 or later · iOS 18+ · macOS 15+ · No third-party dependencies

[Installation](#installation) · [Quick start](#quick-start) · [Storage and export](#storage-export-and-cleanup) · [Privacy](#privacy) · [License](#license)

## Installation

### Xcode

Choose **File → Add Package Dependencies**, enter the repository URL, and add the **CxjLogging** product to the target that imports it.

```text
https://github.com/coxijcake/CxjLogging.git
```

For the first test release, select **Exact Version** and enter `0.1.0` once the tag is available. To try the SDK before publication, choose **Add Local** and select the directory containing `Package.swift`.

### Swift Package Manager

Add the repository to the package dependencies and the product to each consuming target. This example accepts patch updates within the 0.1 series.

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Example",
    platforms: [.iOS(.v18), .macOS(.v15)],
    dependencies: [
        .package(
            url: "https://github.com/coxijcake/CxjLogging.git",
            .upToNextMinor(from: "0.1.0")
        )
    ],
    targets: [
        .target(
            name: "Example",
            dependencies: [.product(name: "CxjLogging", package: "CxjLogging")]
        )
    ]
)
```

For local development with sibling repositories, replace the URL dependency with `.package(path: "../CxjLogging")`.

## Quick start

Create a console logger and keep a channel for each subsystem you want to filter in Console.

```swift
import CxjLogging

let logger = CxjLogger(subsystem: "com.example.app")
let camera = logger.channel("Camera")
camera.info("Capture started")
```

### Save logs to disk

Create the file once during startup in a throwing context. Share the logger across modules and keep the file for export. The example uses the default storage limits and adds two sensitive field names to both privacy filters.

```swift
import CxjLogging

let session = LogSession(metadata: ["environment": "development"])
let privacy = LogPrivacy(additionalSensitiveKeys: ["weight", "height"])
let configuration = try LogFileConfiguration(
    stream: "app",
    maximumSessions: 3,
    maximumSessionBytes: 5 * 1024 * 1024,
    maximumPendingRecords: 2_000,
    maximumPendingBytes: 1024 * 1024
)
let file = try LogFile(configuration: configuration, session: session, privacy: privacy)
let logger = CxjLogger(
    subsystem: "com.example.app",
    minimumLevel: .debug,
    privacy: privacy,
    sinks: [file]
)

logger.channel("Camera").info("Capture started", fields: ["attempt": 1])
logger.channel("Network").warning("Retry scheduled", fields: ["delay": 1.5])
```

For file output only, set `consoleEnabled: false` and pass the file in `sinks`. With the console disabled and no sinks, the logger skips all work. The host chooses which outputs to enable in Debug and Release.

### Channels and additional destinations

Levels in ascending order are `trace`, `debug`, `info`, `notice`, `warning`, `error` and `fault`. The default minimum is `info`. Disabled levels skip message and field evaluation. Call sites provide file ID, function and line automatically. Use `channel.error(error)` for a Swift error. This captures type, NSError domain and code and excludes the description and userInfo.

Implement `LogSink` for another destination. The call is synchronous and may arrive from any thread. Keep it short, avoid calling the same logger recursively and move expensive operations to a background worker. For example, a reporting adapter can ignore all entries below `.error`. No reporting SDK is included. The console prints the level and message. Sinks also receive the structured fields.

## Using the logger in a rendering package

Add the CxjLogging product to the renderer target. Let the host choose the log level, privacy policy and sinks. Create a channel once when constructing the engine.

```swift
import CxjLogging

public struct RenderEngine: Sendable {
    private let log: LogChannel

    public init(logger: any Logging) {
        log = logger.channel("RenderEngine")
    }

    public func didFinishExport(frameCount: Int) {
        log.info("Export completed", fields: ["frames": .integer(frameCount)])
    }
}
```

Pass the host's logger to `RenderEngine(logger: logger)` to share its file and session. For a separate subsystem, inject another `CxjLogger` with the same `LogFile` sink. Avoid opening a second writer on the same stream. Prefer aggregate metrics and failures over per-frame logging because field preparation and sink calls run on the caller's thread.

## Structured records

Create one `LogSession` per launch, then use a **distinct stream name** for each independent journal. Each stream has its own file limits and export. Keep one live writer per directory and stream. Cross-process writes are unsupported.

```swift
let events = try LogFile(
    configuration: .init(stream: "events-example"),
    session: session
)
events.record(type: "event", fields: [
    "name": "scan_completed",
    "properties": .object(["success": true, "duration": 0.21])
])
```

Values support strings, integers, doubles, booleans, objects, arrays, null and explicit redaction. Nonfinite doubles become JSON null. Use explicit cases such as `.string(name)` for Swift variables. A session header carries the ID, start time, stream, optional system metadata and your own metadata. Disable automatic app, OS and machine information with `includeSystemInfo: false`. Each data row reserves `ts`, `type`, `seq` and `session_id`. Sequence numbers order entries within a stream. The timestamp uses ISO 8601 UTC. Streams sharing a session can be correlated by ID and timestamp.

## Privacy

The package includes [PrivacyInfo.xcprivacy](Sources/CxjLogging/PrivacyInfo.xcprivacy). Its built-in destinations use OSLog and local files. CxjLogging has no networking or tracking code. By default, the session header includes the app’s bundle identifier, version, build, operating system and machine model when available. Pass `includeSystemInfo: false` to `LogSession` to omit them. Review your app’s own disclosures if you add an external sink or upload exports.

### Message interpolation

Use `privacy: .private` to replace an interpolated value with `[REDACTED]` and `privacy: .public` to show a value. The annotations apply to individual expressions on every log level, including `log(_:_:fields:)`.

```swift
let userID = "example"
let status = 200
let network = CxjLogger(subsystem: "com.example.app").channel("Network")
network.info("User \(userID, privacy: .private), status \(status, privacy: .public)")
// User [REDACTED], status 200
```

CxjLogging discards private values before text sanitization, OSLog, custom sinks and file export. Private expressions are never evaluated, so keep side effects outside the interpolation. Public values still pass through `sanitizeText`. Unmarked interpolations and prebuilt strings remain visible by default. To prepare an annotated message before logging, give it the type `LogMessage`.

### Structured fields

By default, `LogPrivacy()` masks the keys in `LogPrivacy.defaultSensitiveKeys`, including passwords, tokens, cookies, API keys, email and user ID. Matching is recursive, case-insensitive and ignores separators. For example, `userID` also matches `user_id`.

```swift
// Extend the defaults.
let extended = LogPrivacy(additionalSensitiveKeys: ["account"])

// Start from the defaults and remove one key using its exact spelling in the set.
let customized = LogPrivacy(
    sensitiveKeys: LogPrivacy.defaultSensitiveKeys.subtracting(["userID"])
)

// Replace the defaults entirely, or turn off automatic key matching.
let custom = LogPrivacy(sensitiveKeys: ["account", "email"])
let manual = LogPrivacy(sensitiveKeys: [])
```

`additionalSensitiveKeys` extends the selected set. Omitted keys can appear in plain text. Explicit `.redacted` values, `privacy: .private` interpolations and `sanitizeText` still work with an empty set.

Pass the same policy to both `CxjLogger` and `LogFile` for consistent results. The logger filters fields before sink delivery. The file applies its own policy to incoming entries, metadata and direct events. Either layer can redact a field, and a later layer cannot restore its value. Use a fast, thread-safe, idempotent `sanitizeText` because both layers can run it.

**Do not put secrets in literals, prebuilt strings or public interpolations.** Free text, key names, categories and identifiers are not automatically classified. Console text is public to OSLog, files and exports are plain text. Keep raw request bodies, photos, health data and credentials out of logs. File-only rules cannot protect other sinks. Adding a file sink does not capture messages sent directly to a different OSLog logger.

## Storage, export and cleanup

```swift
try await file.flush()
let ids = try await file.sessions() // oldest first
let all = try await file.export()
let one = try await file.export(sessionID: session.id)
// Share each URL, then remove the snapshots after sharing finishes.
try await file.clear()
```

- Defaults per stream are three sessions, 5 MiB per file, 2,000 pending entries and an estimated 1 MiB queue. Set the limits and root directory with `LogFileConfiguration`. Stream names accept ASCII letters, numbers, underscores and hyphens.
- The first write opens the session under `Application Support/CxjLogging/<stream>` and prunes old sessions. The stream directory is excluded from backup. Compaction retains the header and recent complete JSON lines, leaving about 20% headroom where possible.
- Producers enqueue in memory. JSON row encoding and file I/O run on a worker and a serial actor. Queue overflow evicts older entries. An individual record too large for the queue or file is discarded. A `dropped` row reports losses. Rotation removes old records separately. A failed disk write retains one batch for retry and reports the failure to OSLog.
- Await `flush()` at lifecycle boundaries where possible. It drains pending records to the filesystem. Abrupt termination can lose unflushed data. This package is not a crash recorder.
- Export drains pending writes and returns a standalone JSONL file in the temporary directory. Missing data throws `LogFileError.noSessions` or `.sessionNotFound`. The caller owns each snapshot and should remove it with `FileManager.default.removeItem(at:)` after sharing finishes.
- `clear()` discards pending records and deletes retained session files for this stream only. It leaves existing export snapshots intact. Subsequent logging resumes with the same launch ID.

## Development

Run the tests and build for iOS from the package root.

```sh
swift test
xcodebuild -scheme CxjLogging -configuration Release -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO build
```

## License

CxjLogging is available under the [MIT License](LICENSE).
