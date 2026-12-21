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
    private static let outputPublicationInterval: TimeInterval = 0.05

    public private(set) var blocks: [CommandBlock] = []
    public private(set) var blocksRevision: UInt64 = 0
    public private(set) var bookmarkedBlockIDs: Set<UUID> = []
    public private(set) var currentDirectory: String
    public private(set) var isAlternateScreenActive: Bool = false
    public private(set) var isPromptActive: Bool = false

    private var pendingCommandLine: String?
    private var activeBlockIndex: Int?
    private var activeLineBuffer: ANSILineBuffer?
    private var activeBlockHasANSIBytes: Bool = false
    private var lastOutputPublicationAt: Date?
    private var outputPublicationTask: Task<Void, Never>?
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

    public func isBookmarked(_ blockID: UUID) -> Bool {
        bookmarkedBlockIDs.contains(blockID)
    }

    @discardableResult
    public func toggleBookmark(for blockID: UUID) -> Bool {
        guard blocks.contains(where: { $0.id == blockID }) else { return false }
        if bookmarkedBlockIDs.remove(blockID) != nil {
            return false
        }
        bookmarkedBlockIDs.insert(blockID)
        return true
    }

    public func apply(_ events: [SemanticEvent], at timestamp: Date = Date()) {
        var didChangeBlocks = false
        var didUpdateOutput = false

        for event in events {
            switch event {
            case .promptStart:
                isPromptActive = true
                if let idx = activeBlockIndex, blocks.indices.contains(idx), blocks[idx].isRunning {
                    finalizeBlock(at: idx, exitCode: nil, timestamp: timestamp)
                    didChangeBlocks = true
                }

            case .commandInputStart:
                isPromptActive = true

            case .commandLine(let cmd):
                pendingCommandLine = cmd

            case .commandExecuted:
                isPromptActive = false
                let cmd = pendingCommandLine?.trimmingCharacters(in: .newlines) ?? ""
                pendingCommandLine = nil

                // If a shell theme or hook missed the previous completion marker,
                // the next preexec proves that command has returned to the prompt.
                if let idx = activeBlockIndex,
                   blocks.indices.contains(idx),
                   blocks[idx].isRunning {
                    finalizeBlock(at: idx, exitCode: nil, timestamp: timestamp)
                    didChangeBlocks = true
                }

                let block = CommandBlock(
                    command: cmd,
                    cwd: currentDirectory,
                    startedAt: timestamp,
                    isRunning: true
                )
                blocks.append(block)
                if blocks.count > maxStoredBlocks {
                    let overflow = blocks.count - maxStoredBlocks
                    let removedIDs = Set(blocks.prefix(overflow).map(\.id))
                    blocks.removeFirst(overflow)
                    bookmarkedBlockIDs.subtract(removedIDs)
                }
                activeBlockIndex = blocks.count - 1
                activeLineBuffer = ANSILineBuffer()
                activeBlockHasANSIBytes = false
                didChangeBlocks = true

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
                didUpdateOutput = true

            case .outputText(let text):
                guard !isAlternateScreenActive,
                      let idx = activeBlockIndex,
                      blocks.indices.contains(idx),
                      blocks[idx].isRunning,
                      !activeBlockHasANSIBytes else {
                    continue
                }
                appendOutput(text, toBlockAt: idx)
                didUpdateOutput = true

            case .commandFinished(let exitCode):
                guard let idx = activeBlockIndex, blocks.indices.contains(idx) else {
                    continue
                }
                finalizeBlock(at: idx, exitCode: exitCode, timestamp: timestamp)
                didChangeBlocks = true

            case .workingDirectoryChanged(let path):
                currentDirectory = path

            case .alternateScreenChanged(let active):
                isAlternateScreenActive = active
            }
        }

        if didChangeBlocks {
            outputPublicationTask?.cancel()
            outputPublicationTask = nil
            publishBlocks(at: timestamp)
        } else if didUpdateOutput {
            scheduleOutputPublication(at: timestamp)
        }
    }

    public func clear() {
        outputPublicationTask?.cancel()
        outputPublicationTask = nil
        lastOutputPublicationAt = nil
        blocks.removeAll()
        bookmarkedBlockIDs.removeAll()
        activeBlockIndex = nil
        activeLineBuffer = nil
        pendingCommandLine = nil
        publishBlocks(at: Date())
    }

    private func scheduleOutputPublication(at timestamp: Date) {
        let elapsed = lastOutputPublicationAt.map { max(0, timestamp.timeIntervalSince($0)) } ?? .infinity
        guard elapsed < Self.outputPublicationInterval else {
            publishBlocks(at: timestamp)
            return
        }

        guard outputPublicationTask == nil else { return }
        let delay = Self.outputPublicationInterval - elapsed
        outputPublicationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.outputPublicationTask = nil
            self.publishBlocks(at: Date())
        }
    }

    private func publishBlocks(at timestamp: Date) {
        if let idx = activeBlockIndex,
           blocks.indices.contains(idx),
           blocks[idx].isRunning,
           activeBlockHasANSIBytes,
           let buffer = activeLineBuffer {
            let plain = buffer.plainText()
            blocks[idx].styledLines = buffer.allSegments(maxCharacters: maxOutputCharsPerBlock)
            if plain.count <= maxOutputCharsPerBlock {
                blocks[idx].output = plain
            } else {
                blocks[idx].output = String(plain.prefix(maxOutputCharsPerBlock))
                blocks[idx].isOutputTruncated = true
                activeLineBuffer = nil
            }
        }

        // Mutations to a struct nested in an observed array don't always
        // invalidate SwiftUI's collection dependency, so publish one snapshot
        // at a bounded cadence while output is streaming.
        let snapshot = blocks
        blocks = snapshot
        blocksRevision &+= 1
        lastOutputPublicationAt = timestamp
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
