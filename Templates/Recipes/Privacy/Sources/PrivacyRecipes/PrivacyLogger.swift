import Foundation
import OSLog
import os

public enum LogLevel: String, Sendable, Equatable {
    case debug
    case info
    case notice
    case warning
    case error
    case fault
}

/// Wraps user content, secrets, prompts, or model completions so string interpolation
/// never leaks raw content into logs or diagnostics.
public struct RedactedText: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let byteCount: Int

    public init(_ sensitiveText: String) {
        self.byteCount = sensitiveText.utf8.count
    }

    public init(byteCount: Int) {
        self.byteCount = max(0, byteCount)
    }

    public var description: String {
        "<redacted:\(byteCount)B>"
    }

    public var debugDescription: String {
        description
    }
}

public enum LogField: Sendable, Equatable {
    case publicMetadata(key: String, value: String)
    case redacted(key: String, value: RedactedText)

    public var key: String {
        switch self {
        case .publicMetadata(let key, _), .redacted(let key, _):
            return key
        }
    }

    public var safeRenderedValue: String {
        switch self {
        case .publicMetadata(_, let value):
            return LogSanitizer.sanitizePublicValue(value)
        case .redacted(_, let redacted):
            return redacted.description
        }
    }
}

public enum LogSanitizer {
    private static let patterns: [String] = [
        #"(?i)bearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
        #"\bsk-[A-Za-z0-9_-]{12,}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{16,}\b"#,
        #"(?i)(api[_-]?key|token|secret|password)\s*[:=]\s*\S+"#,
    ]

    public static func sanitizePublicValue(_ value: String) -> String {
        var sanitized = value
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
                sanitized = regex.stringByReplacingMatches(
                    in: sanitized,
                    options: [],
                    range: range,
                    withTemplate: "<redacted-secret>"
                )
            }
        }
        return sanitized
    }
}

public struct RecordedLogEntry: Sendable, Equatable {
    public let level: LogLevel
    public let category: String
    public let event: String
    public let renderedMessage: String
}

public protocol LogSink: Sendable {
    func emit(level: LogLevel, category: String, event: String, fields: [LogField])
}

/// Production OSLog sink that emits only sanitized public metadata and explicit redacted summaries.
public struct OSLogSink: LogSink, Sendable {
    public let subsystem: String

    public init(subsystem: String) {
        self.subsystem = subsystem
    }

    public func emit(level: LogLevel, category: String, event: String, fields: [LogField]) {
        let logger = Logger(subsystem: subsystem, category: category)
        let message = PrivacyLogger.formatMessage(event: event, fields: fields)

        switch level {
        case .debug:
            logger.debug("\(message, privacy: .public)")
        case .info:
            logger.info("\(message, privacy: .public)")
        case .notice:
            logger.notice("\(message, privacy: .public)")
        case .warning:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        case .fault:
            logger.fault("\(message, privacy: .public)")
        }
    }
}

/// Deterministic in-memory fake log sink for asserting redaction invariants in unit tests.
public final class RecordingLogSink: LogSink, Sendable {
    private let entries = OSAllocatedUnfairLock<[RecordedLogEntry]>(initialState: [])

    public init() {}

    public func emit(level: LogLevel, category: String, event: String, fields: [LogField]) {
        let rendered = PrivacyLogger.formatMessage(event: event, fields: fields)
        let entry = RecordedLogEntry(level: level, category: category, event: event, renderedMessage: rendered)
        entries.withLock { $0.append(entry) }
    }

    public func snapshot() -> [RecordedLogEntry] {
        entries.withLock { $0 }
    }
}

/// Privacy-aware logger facade. Keeps raw user content, secrets, prompts, and completions
/// out of emitted log payloads by construction.
public struct PrivacyLogger: Sendable {
    public let category: String
    private let sink: any LogSink

    public init(subsystem: String, category: String) {
        self.category = category
        self.sink = OSLogSink(subsystem: subsystem)
    }

    public init(category: String, sink: any LogSink) {
        self.category = category
        self.sink = sink
    }

    public func log(_ level: LogLevel, event: String, fields: [LogField] = []) {
        sink.emit(level: level, category: category, event: event, fields: fields)
    }

    public func info(_ event: String, fields: [LogField] = []) {
        log(.info, event: event, fields: fields)
    }

    public func warning(_ event: String, fields: [LogField] = []) {
        log(.warning, event: event, fields: fields)
    }

    public func error(_ event: String, fields: [LogField] = []) {
        log(.error, event: event, fields: fields)
    }

    public static func formatMessage(event: String, fields: [LogField]) -> String {
        let safeEvent = LogSanitizer.sanitizePublicValue(event)
        guard !fields.isEmpty else {
            return safeEvent
        }
        let pairs = fields.map { field in
            "\(field.key)=\(field.safeRenderedValue)"
        }
        return "\(safeEvent) [\(pairs.joined(separator: ", "))]"
    }
}
