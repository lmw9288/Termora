import AppKit
import Foundation
import NeuralTermCore
import OSLog

/// Small local diagnostics log. Callers should pass event metadata only—never prompts,
/// commands, terminal output, URLs, or credentials.
enum RuntimeLog {
    enum Level: String {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    private static let queue = DispatchQueue(label: "com.neuralterm.runtime-log")
    private static let logger = Logger(subsystem: "com.neuralterm.app", category: "runtime")
    private static let maximumFileSize = 2 * 1024 * 1024
    private static let backupCount = 3

    private static var directoryURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Termora", isDirectory: true)
    }

    private static var logURL: URL {
        directoryURL.appendingPathComponent("termora.log", isDirectory: false)
    }

    static func info(_ event: String, fields: [String: String] = [:]) {
        write(.info, event, fields: fields)
    }

    static func warning(_ event: String, fields: [String: String] = [:]) {
        write(.warning, event, fields: fields)
    }

    static func error(_ event: String, fields: [String: String] = [:]) {
        write(.error, event, fields: fields)
    }

    static func errorDetails(_ error: Error) -> [String: String] {
        let nsError = error as NSError
        var fields = [
            "error_type": String(reflecting: type(of: error)),
            "error_domain": nsError.domain,
            "error_code": String(nsError.code)
        ]

        if case let LLMProviderError.httpError(statusCode, _) = error {
            fields["http_status"] = String(statusCode)
        } else if case let AgentSDKBridgeError.agentFailed(_, statusCode, errorCode) = error {
            if let statusCode { fields["http_status"] = String(statusCode) }
            if let errorCode { fields["provider_code"] = errorCode }
        }
        return fields
    }

    @MainActor
    static func openFolder() {
        queue.sync {
            do {
                try ensureDirectory()
            } catch {
                logger.error("Could not create the diagnostics log folder.")
            }
        }
        NSWorkspace.shared.open(directoryURL)
    }

    private static func write(_ level: Level, _ event: String, fields: [String: String]) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let details = fields.keys.sorted().map { key in
            "\(safe(key))=\"\(safe(fields[key] ?? ""))\""
        }.joined(separator: " ")
        let line = "\(timestamp) [\(level.rawValue)] \(safe(event))"
            + (details.isEmpty ? "" : " \(details)")
            + "\n"

        queue.sync {
            append(line)
        }

        switch level {
        case .info:
            logger.info("\(line.trimmingCharacters(in: .newlines), privacy: .public)")
        case .warning:
            logger.warning("\(line.trimmingCharacters(in: .newlines), privacy: .public)")
        case .error:
            logger.error("\(line.trimmingCharacters(in: .newlines), privacy: .public)")
        }
    }

    private static func append(_ line: String) {
        do {
            try ensureDirectory()
            try rotateIfNeeded()
            let fileManager = FileManager.default
            if !fileManager.fileExists(atPath: logURL.path) {
                fileManager.createFile(
                    atPath: logURL.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            } else {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
            }

            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
        } catch {
            logger.error("Could not append to the diagnostics log.")
        }
    }

    private static func ensureDirectory() throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }
    }

    private static func rotateIfNeeded() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: logURL.path),
              let attributes = try? fileManager.attributesOfItem(atPath: logURL.path) else {
            return
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size >= maximumFileSize else { return }

        for index in stride(from: backupCount, through: 1, by: -1) {
            let source = index == 1
                ? logURL
                : directoryURL.appendingPathComponent("termora.\(index - 1).log")
            let destination = directoryURL.appendingPathComponent("termora.\(index).log")
            guard fileManager.fileExists(atPath: source.path) else { continue }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    private static func safe(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .prefix(256)
            .description
    }
}
