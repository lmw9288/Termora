import Foundation

public struct OpenAICompatibleConfig: Sendable, Equatable {
    public var baseURL: URL
    public var model: String
    public var apiKey: String

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:11434/v1")!,
        model: String = "qwen2.5-coder:7b",
        apiKey: String = ""
    ) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
    }
}

public enum LLMProviderError: Error, LocalizedError {
    case invalidEndpoint
    case httpError(statusCode: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid LLM endpoint URL."
        case .httpError(let code, let message):
            return "LLM request failed (\(code)): \(message)"
        }
    }
}

/// Zero-dependency streaming client for OpenAI-compatible Chat Completions APIs
/// (works with OpenAI, Ollama /v1, LM Studio, OpenRouter, DeepSeek, etc.).
public struct OpenAICompatibleProvider: LLMProvider {
    public let config: OpenAICompatibleConfig

    public var displayName: String {
        config.model
    }

    public init(config: OpenAICompatibleConfig) {
        self.config = config
    }

    public func streamCommandSuggestion(
        prompt: String,
        context: TerminalAIContext
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let system = """
        You are NeuralTerm's macOS zsh assistant.
        Return ONLY the exact single-line or multi-line zsh command that solves the user's request.
        Do not wrap in markdown code fences unless necessary; prefer plain raw shell command text with no prose.
        """
        let recentSummary = formatRecentBlocks(context.recentBlocks)
        let gitLine = context.gitStatus.map { "Git: \($0.branch)\($0.isDirty ? " (dirty)" : "")" } ?? "Git: none"
        let user = """
        OS: macOS (arm64)
        Shell: zsh
        CWD: \(context.currentDirectory)
        \(gitLine)
        Recent commands:
        \(recentSummary)

        User request: \(prompt)
        """
        return streamChat(system: system, user: user)
    }

    public func streamDiagnosis(
        block: CommandBlock,
        context: TerminalAIContext
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let system = """
        You are NeuralTerm's terminal error diagnostician on macOS (zsh).
        Be concise and practical:
        1. Explain why the command failed in 1-2 sentences.
        2. Provide the exact fixed zsh command in a ```zsh code block if applicable.
        """
        let target = context.targetBlock ?? block
        let user = """
        CWD: \(target.cwd)
        Command: \(target.command)
        Exit Code: \(target.exitCode.map(String.init) ?? "unknown")
        Output:
        \(target.output)
        """
        return streamChat(system: system, user: user)
    }

    private func formatRecentBlocks(_ blocks: [CommandBlock]) -> String {
        if blocks.isEmpty { return "(none)" }
        return blocks.map { block in
            let code = block.exitCode.map(String.init) ?? "running"
            return "$ \(block.command) [exit=\(code), cwd=\(block.cwd)]"
        }.joined(separator: "\n")
    }

    private func streamChat(system: String, user: String) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let cfg = config
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let endpoint = cfg.baseURL.appendingPathComponent("chat/completions")
                    var request = URLRequest(url: endpoint)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if !cfg.apiKey.isEmpty {
                        request.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
                    }

                    let payload = ChatCompletionRequest(
                        model: cfg.model,
                        stream: true,
                        temperature: 0.2,
                        messages: [
                            .init(role: "system", content: system),
                            .init(role: "user", content: user)
                        ]
                    )
                    request.httpBody = try JSONEncoder().encode(payload)

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw LLMProviderError.invalidEndpoint
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var errorBody = ""
                        for try await line in bytes.lines {
                            errorBody += line
                            if errorBody.count > 512 { break }
                        }
                        throw LLMProviderError.httpError(statusCode: http.statusCode, message: errorBody)
                    }

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let dataPart = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if dataPart == "[DONE]" {
                            continuation.yield(.completed)
                            continuation.finish()
                            return
                        }
                        guard let jsonData = dataPart.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(ChatCompletionChunk.self, from: jsonData),
                              let delta = chunk.choices.first?.delta.content,
                              !delta.isEmpty else {
                            continue
                        }
                        continuation.yield(.delta(delta))
                    }

                    continuation.yield(.completed)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

private struct ChatCompletionRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let stream: Bool
    let temperature: Double
    let messages: [Message]
}

private struct ChatCompletionChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable {
            let content: String?
        }
        let delta: Delta
    }
    let choices: [Choice]
}
