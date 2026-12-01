import Foundation
import Observation

/// Represents a single structured command execution captured from the terminal stream.
public struct CommandBlock: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var command: String
    public var cwd: String
    public var output: String
    public var styledLines: [[ANSISegment]]
    public var exitCode: Int32?
    public let startedAt: Date
    public var finishedAt: Date?
    public var isRunning: Bool
    public var isOutputTruncated: Bool

    public init(
        id: UUID = UUID(),
        command: String,
        cwd: String,
        output: String = "",
        styledLines: [[ANSISegment]] = [],
        exitCode: Int32? = nil,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        isRunning: Bool = true,
        isOutputTruncated: Bool = false
    ) {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.output = output
        self.styledLines = styledLines
        self.exitCode = exitCode
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.isRunning = isRunning
        self.isOutputTruncated = isOutputTruncated
    }

    public var duration: TimeInterval? {
        guard let finishedAt else { return nil }
        return finishedAt.timeIntervalSince(startedAt)
    }

    public var isFailed: Bool {
        guard let exitCode else { return false }
        return exitCode != 0
    }
}

/// Maintains the ordered history of `CommandBlock`s and live terminal semantic state
/// for a single terminal pane/session.
@MainActor
@Observable
public final class BlockStore {
    public private(set) var blocks: [CommandBlock] = []
    public private(set) var currentDirectory: String
    public private(set) var isAlternateScreenActive: Bool = false
    public private(set) var isPromptActive: Bool = false

    private var pendingCommandLine: String?
    private var activeBlockIndex: Int?
    private var activeLineBuffer: ANSILineBuffer?
    private var activeBlockHasANSIBytes: Bool = false
    private let maxOutputCharsPerBlock: Int
    private let maxStoredBlocks: Int

    public init(
        initialDirectory: String = NSHomeDirectory(),
        maxOutputCharsPerBlock: Int = 128_000,
        maxStoredBlocks: Int = 500
    ) {
        self.currentDirectory = initialDirectory
        self.maxOutputCharsPerBlock = maxOutputCharsPerBlock
        self.maxStoredBlocks = maxStoredBlocks
    }

    public var activeBlock: CommandBlock? {
        guard let idx = activeBlockIndex, blocks.indices.contains(idx) else { return nil }
        return blocks[idx]
    }

    public func apply(_ events: [SemanticEvent], at timestamp: Date = Date()) {
        for event in events {
            switch event {
            case .promptStart:
                isPromptActive = true
                if let idx = activeBlockIndex, blocks.indices.contains(idx), blocks[idx].isRunning {
                    finalizeBlock(at: idx, exitCode: nil, timestamp: timestamp)
                }

            case .commandInputStart:
                isPromptActive = true

            case .commandLine(let cmd):
                pendingCommandLine = cmd

            case .commandExecuted:
                isPromptActive = false
                let cmd = pendingCommandLine?.trimmingCharacters(in: .newlines) ?? ""
                pendingCommandLine = nil

                let block = CommandBlock(
                    command: cmd,
                    cwd: currentDirectory,
                    startedAt: timestamp,
                    isRunning: true
                )
                blocks.append(block)
                if blocks.count > maxStoredBlocks {
                    let overflow = blocks.count - maxStoredBlocks
                    blocks.removeFirst(overflow)
                }
                activeBlockIndex = blocks.count - 1
                activeLineBuffer = ANSILineBuffer()
                activeBlockHasANSIBytes = false

            case .ansiOutputBytes(let data):
                guard !isAlternateScreenActive,
                      let idx = activeBlockIndex,
                      blocks.indices.contains(idx),
                      blocks[idx].isRunning,
                      !blocks[idx].isOutputTruncated else {
                    continue
                }
                activeBlockHasANSIBytes = true
                activeLineBuffer?.append(data)
                if let buf = activeLineBuffer {
                    let plain = buf.plainText()
                    if plain.count <= maxOutputCharsPerBlock {
                        blocks[idx].styledLines = buf.allSegments(maxCharacters: maxOutputCharsPerBlock)
                        blocks[idx].output = plain
                    } else {
                        blocks[idx].styledLines = buf.allSegments(maxCharacters: maxOutputCharsPerBlock)
                        blocks[idx].output = String(plain.prefix(maxOutputCharsPerBlock))
                        blocks[idx].isOutputTruncated = true
                        activeLineBuffer = nil
                    }
                }

            case .outputText(let text):
                guard !isAlternateScreenActive,
                      let idx = activeBlockIndex,
                      blocks.indices.contains(idx),
                      blocks[idx].isRunning,
                      !activeBlockHasANSIBytes else {
                    continue
                }
                appendOutput(text, toBlockAt: idx)

            case .commandFinished(let exitCode):
                guard let idx = activeBlockIndex, blocks.indices.contains(idx) else {
                    continue
                }
                finalizeBlock(at: idx, exitCode: exitCode, timestamp: timestamp)

            case .workingDirectoryChanged(let path):
                currentDirectory = path

            case .alternateScreenChanged(let active):
                isAlternateScreenActive = active
            }
        }
    }

    public func clear() {
        blocks.removeAll()
        activeBlockIndex = nil
        activeLineBuffer = nil
        pendingCommandLine = nil
    }

    private func finalizeBlock(at idx: Int, exitCode: Int32?, timestamp: Date) {
        if let buf = activeLineBuffer, activeBlockHasANSIBytes {
            blocks[idx].styledLines = buf.allSegments()
            blocks[idx].output = trimTrailingNewlines(buf.plainText())
        } else {
            blocks[idx].output = trimTrailingNewlines(blocks[idx].output)
        }
        blocks[idx].exitCode = exitCode
        blocks[idx].isRunning = false
        blocks[idx].finishedAt = timestamp
        activeBlockIndex = nil
        activeLineBuffer = nil
        activeBlockHasANSIBytes = false
    }

    private func appendOutput(_ text: String, toBlockAt idx: Int) {
        if blocks[idx].output.count >= maxOutputCharsPerBlock {
            blocks[idx].isOutputTruncated = true
            return
        }
        let remaining = maxOutputCharsPerBlock - blocks[idx].output.count
        if text.count <= remaining {
            blocks[idx].output.append(text)
        } else {
            blocks[idx].output.append(String(text.prefix(remaining)))
            blocks[idx].isOutputTruncated = true
        }
    }

    private func trimTrailingNewlines(_ s: String) -> String {
        var result = s
        while result.last == "\n" || result.last == "\r" {
            result.removeLast()
        }
        return result
    }
}
