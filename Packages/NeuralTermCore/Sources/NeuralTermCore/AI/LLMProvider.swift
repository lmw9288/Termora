import Foundation

/// Structured context snapshot assembled from recent CommandBlocks for AI prompts.
public struct TerminalAIContext: Sendable, Equatable {
    public let currentDirectory: String
    public let gitStatus: GitRepoStatus?
    public let recentBlocks: [CommandBlock]
    public let targetBlock: CommandBlock?
    public let redactionCount: Int

    public init(
        currentDirectory: String,
        gitStatus: GitRepoStatus? = nil,
        recentBlocks: [CommandBlock],
        targetBlock: CommandBlock? = nil,
        redactionCount: Int = 0
    ) {
        self.currentDirectory = currentDirectory
        self.gitStatus = gitStatus
        self.recentBlocks = recentBlocks
        self.targetBlock = targetBlock
        self.redactionCount = redactionCount
    }
}

/// Builds bounded, secret-redacted context payloads from `CommandBlock` history.
public struct ContextBuilder: Sendable {
    private let redactor: SecretRedactor
    private let maxOutputChars: Int

    public init(redactor: SecretRedactor = SecretRedactor(), maxOutputChars: Int = 6_000) {
        self.redactor = redactor
        self.maxOutputChars = maxOutputChars
    }

    public func build(
        currentDirectory: String,
        gitStatus: GitRepoStatus? = nil,
        blocks: [CommandBlock],
        targetBlock: CommandBlock? = nil,
        recentLimit: Int = 5
    ) -> TerminalAIContext {
        var totalRedactions = 0

        func sanitizeBlock(_ block: CommandBlock) -> CommandBlock {
            let cmdRes = redactor.redact(block.command)
            let trimmedOut = truncateHeadTail(block.output, limit: maxOutputChars)
            let outRes = redactor.redact(trimmedOut)
            totalRedactions += cmdRes.redactionCount + outRes.redactionCount

            var copy = block
            copy.command = cmdRes.text
            copy.output = outRes.text
            return copy
        }

        let recent = Array(blocks.suffix(recentLimit)).map(sanitizeBlock)
        let sanitizedTarget = targetBlock.map(sanitizeBlock)

        return TerminalAIContext(
            currentDirectory: currentDirectory,
            gitStatus: gitStatus,
            recentBlocks: recent,
            targetBlock: sanitizedTarget,
            redactionCount: totalRedactions
        )
    }

    private func truncateHeadTail(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 80 else { return text }
        let headCount = limit / 3
        let tailCount = limit - headCount - 40
        let head = text.prefix(headCount)
        let tail = text.suffix(tailCount)
        let omitted = text.count - headCount - tailCount
        return "\(head)\n\n... [\(omitted) chars omitted] ...\n\n\(tail)"
    }
}

public enum AIStreamChunk: Sendable, Equatable {
    case thinking(String)
    case delta(String)
    case completed
}

public protocol LLMProvider: Sendable {
    var displayName: String { get }
    func streamText(systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<AIStreamChunk, Error>
    func streamCommandSuggestion(prompt: String, context: TerminalAIContext) -> AsyncThrowingStream<AIStreamChunk, Error>
    func streamDiagnosis(block: CommandBlock, context: TerminalAIContext) -> AsyncThrowingStream<AIStreamChunk, Error>
}
