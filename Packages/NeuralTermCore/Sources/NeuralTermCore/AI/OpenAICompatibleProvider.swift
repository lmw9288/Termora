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
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid LLM endpoint URL."
        case .httpError(let code, let message):
            return "LLM request failed (\(code)): \(message)"
        case .emptyResponse:
            return "模型响应为空，请检查模型是否可用、Base URL 是否正确或查看 API Key 权限。"
        }
    }
}

/// Zero-dependency streaming client for OpenAI-compatible Chat Completions APIs
/// (works with OpenAI, Ollama /v1, LM Studio, OpenRouter, DeepSeek, reasoning models,
/// and gateways that ignore `stream: true` and return plain JSON).
public struct OpenAICompatibleProvider: LLMProvider {
    public let config: OpenAICompatibleConfig

    public var displayName: String {
        config.model
    }

    public init(config: OpenAICompatibleConfig) {
        self.config = config
    }

    public static func chatCompletionsEndpoint(for baseURL: URL) -> URL {
        let trimmedPath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmedPath.hasSuffix("chat/completions") {
            return baseURL
        }
        if trimmedPath.isEmpty {
            return baseURL.appendingPathComponent("v1").appendingPathComponent("chat/completions")
        }
        return baseURL.appendingPathComponent("chat/completions")
    }

    /// Parses either a single SSE JSON payload or a full non-streaming Chat Completions JSON response.
    public static func extractChunks(from jsonData: Data) -> (thinking: String?, content: String?, errorMessage: String?) {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return (nil, nil, nil)
        }

        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty {
            return (nil, nil, msg)
        }

        if let choices = obj["choices"] as? [[String: Any]], let first = choices.first {
            if let delta = first["delta"] as? [String: Any] {
                let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
                let content = delta["content"] as? String
                return (reasoning, content, nil)
            }
            if let message = first["message"] as? [String: Any] {
                let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
                let content = message["content"] as? String
                return (reasoning, content, nil)
            }
            if let text = first["text"] as? String {
                return (nil, text, nil)
            }
        }

        // Native Ollama /api/chat fallback
        if let message = obj["message"] as? [String: Any], let content = message["content"] as? String {
            return (nil, content, nil)
        }

        return (nil, nil, nil)
    }

    public struct AgentObservation: Sendable, Equatable {
        public let command: String
        public let exitCode: Int32?
        public let output: String

        public init(command: String, exitCode: Int32?, output: String) {
            self.command = command
            self.exitCode = exitCode
            self.output = output
        }
    }

    public func streamCommandSuggestion(
        prompt: String,
        context: TerminalAIContext
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        streamAgentStep(goal: prompt, observations: [], context: context)
    }

    /// Runs a minimal live completion request to verify endpoint, API key, model name, and parameter compatibility.
    public func testConnection() async throws -> Int {
        let start = Date()
        let stream = streamChat(
            system: "Reply briefly with OK.",
            user: "ping"
        )
        for try await chunk in stream {
            switch chunk {
            case .delta, .completed:
                return max(1, Int(Date().timeIntervalSince(start) * 1000))
            case .thinking:
                break
            }
        }
        return max(1, Int(Date().timeIntervalSince(start) * 1000))
    }

    public func streamAgentStep(
        goal: String,
        observations: [AgentObservation],
        context: TerminalAIContext
    ) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let system = """
        You are NeuralTerm's macOS zsh AI Agent.
        Help the user achieve their terminal goal concisely in Chinese (or match user's language):
        - If a shell command should be run (to inspect or solve the task), briefly state what it does in 1 short sentence and put ONE executable zsh command inside a ```zsh code block.
        - If previous step observations already answer the goal completely, summarize the findings clearly without proposing unnecessary commands.
        - Never propose destructive commands without warning.
        """
        let recentSummary = formatRecentBlocks(context.recentBlocks)
        let gitLine = context.gitStatus.map { "Git: \($0.branch)\($0.isDirty ? " (dirty)" : "")" } ?? "Git: none"
        let obsSection: String
        if observations.isEmpty {
            obsSection = "(none yet)"
        } else {
            obsSection = observations.enumerated().map { idx, obs in
                let code = obs.exitCode.map(String.init) ?? "unknown"
                return """
                Step \(idx + 1):
                $ \(obs.command)
                exit_code: \(code)
                output:
                \(obs.output)
                """
            }.joined(separator: "\n---\n")
        }

        let user = """
        OS: macOS (arm64)
        Shell: zsh
        CWD: \(context.currentDirectory)
        \(gitLine)
        Recent commands:
        \(recentSummary)

        Goal: \(goal)

        Previous agent observations:
        \(obsSection)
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

    /// Returns `true` for reasoning / fixed-sampling models (o1/o3/o4, GPT-5, DeepSeek Reasoner, etc.)
    /// that reject an explicit `temperature` field.
    public static func shouldOmitTemperature(forModel model: String) -> Bool {
        let leaf = (model.split(separator: "/").last.map(String.init) ?? model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let fixedPrefixes = ["o1", "o3", "o4", "gpt-5", "codex-mini", "deepseek-reasoner"]
        return fixedPrefixes.contains { leaf == $0 || leaf.hasPrefix($0 + "-") || leaf.hasPrefix($0 + ".") }
    }

    /// Detects gateways / APIs (including HTTP 200-wrapped Copilot errors) that reject `temperature`.
    public static func isUnsupportedTemperatureError(_ message: String) -> Bool {
        let lower = message.lowercased()
        guard lower.contains("temperature") else { return false }
        return lower.contains("unsupported")
            || lower.contains("not supported")
            || lower.contains("does not support")
            || lower.contains("invalid_request")
    }

    private func streamChat(system: String, user: String) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let cfg = config
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let initialIncludeTemp = !Self.shouldOmitTemperature(forModel: cfg.model)
                    do {
                        try await Self.performStreamRequest(
                            cfg: cfg,
                            system: system,
                            user: user,
                            includeTemperature: initialIncludeTemp,
                            continuation: continuation
                        )
                    } catch let err as LLMProviderError {
                        if initialIncludeTemp,
                           case .httpError(_, let msg) = err,
                           Self.isUnsupportedTemperatureError(msg) {
                            try await Self.performStreamRequest(
                                cfg: cfg,
                                system: system,
                                user: user,
                                includeTemperature: false,
                                continuation: continuation
                            )
                        } else {
                            throw err
                        }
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

    private static func performStreamRequest(
        cfg: OpenAICompatibleConfig,
        system: String,
        user: String,
        includeTemperature: Bool,
        continuation: AsyncThrowingStream<AIStreamChunk, Error>.Continuation
    ) async throws {
        let endpoint = chatCompletionsEndpoint(for: cfg.baseURL)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        if !cfg.apiKey.isEmpty {
            request.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload = ChatCompletionRequest(
            model: cfg.model,
            stream: true,
            temperature: includeTemperature ? 0.2 : nil,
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
                if errorBody.count > 2048 { break }
            }
            throw LLMProviderError.httpError(statusCode: http.statusCode, message: errorBody)
        }

        var emittedAnyContent = false
        var thinkingFallback = ""
        var nonSSEBuffer = ""
        var sawSSE = false

        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty { continue }

            if trimmedLine.hasPrefix("data:") {
                sawSSE = true
                let dataPart = trimmedLine.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if dataPart == "[DONE]" {
                    break
                }
                guard let jsonData = dataPart.data(using: .utf8) else { continue }
                let extracted = extractChunks(from: jsonData)
                if let apiErr = extracted.errorMessage {
                    throw LLMProviderError.httpError(statusCode: http.statusCode, message: apiErr)
                }
                if let thinking = extracted.thinking, !thinking.isEmpty {
                    thinkingFallback += thinking
                    continuation.yield(.thinking(thinking))
                }
                if let content = extracted.content, !content.isEmpty {
                    emittedAnyContent = true
                    continuation.yield(.delta(content))
                }
            } else if !sawSSE {
                if nonSSEBuffer.count < 262_144 {
                    nonSSEBuffer.append(line)
                    nonSSEBuffer.append("\n")
                }
            }
        }

        if !sawSSE && !nonSSEBuffer.isEmpty, let jsonData = nonSSEBuffer.data(using: .utf8) {
            let extracted = extractChunks(from: jsonData)
            if let apiErr = extracted.errorMessage {
                throw LLMProviderError.httpError(statusCode: http.statusCode, message: apiErr)
            }
            if let content = extracted.content, !content.isEmpty {
                emittedAnyContent = true
                continuation.yield(.delta(content))
            } else if let thinking = extracted.thinking, !thinking.isEmpty {
                emittedAnyContent = true
                continuation.yield(.delta(thinking))
            }
        }

        if !emittedAnyContent && !thinkingFallback.isEmpty {
            emittedAnyContent = true
            continuation.yield(.delta(thinkingFallback))
        }

        guard emittedAnyContent else {
            throw LLMProviderError.emptyResponse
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
    let temperature: Double?
    let messages: [Message]
}
