import Foundation
import NeuralTermCore

struct AgentSDKToolResult: Codable, Sendable {
    var executed: Bool
    var output: String
    var exitCode: Int?
    var requiresApproval: Bool?
}

@MainActor
final class AgentSDKBridge {
    private var process: Process?

    func cancel() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    func run(
        config: OpenAICompatibleConfig,
        turns: [OpenAICompatibleProvider.AIConversationTurn],
        terminalContext: String,
        allowsAutomaticCommands: Bool = false,
        onToolCall: @escaping @MainActor (String) async -> AgentSDKToolResult
    ) async throws -> String {
        try await withTaskCancellationHandler {
            try await runProcess(
                config: config,
                turns: turns,
                terminalContext: terminalContext,
                allowsAutomaticCommands: allowsAutomaticCommands,
                onToolCall: onToolCall
            )
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel() }
        }
    }

    private func runProcess(
        config: OpenAICompatibleConfig,
        turns: [OpenAICompatibleProvider.AIConversationTurn],
        terminalContext: String,
        allowsAutomaticCommands: Bool,
        onToolCall: @escaping @MainActor (String) async -> AgentSDKToolResult
    ) async throws -> String {
        try Task.checkCancellation()
        let nodeURL = try NodeRuntime.locateNode()
        guard let runnerURL = Bundle.main.url(forResource: "agent-runner", withExtension: "mjs") else {
            throw AgentSDKBridgeError.runtimeNotBundled
        }

        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = nodeURL
        process.arguments = [runnerURL.path]
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.standardError
        process.environment = NodeRuntime.environment(for: nodeURL)

        let outputHandle = outputPipe.fileHandleForReading
        let lineBuffer = AgentSDKLineBuffer()
        let lineStream = AsyncStream<Data> { continuation in
            outputHandle.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    if let lastLine = lineBuffer.finish() {
                        continuation.yield(lastLine)
                    }
                    handle.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                for line in lineBuffer.append(chunk) {
                    continuation.yield(line)
                }
            }
            continuation.onTermination = { @Sendable _ in
                outputHandle.readabilityHandler = nil
            }
        }

        do {
            try process.run()
        } catch {
            throw AgentSDKBridgeError.launchFailed(error.localizedDescription)
        }
        self.process = process

        let conversation = turns.compactMap { turn -> String? in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let role = turn.role == "assistant" ? "Assistant" : "User"
            return "\(role):\n\(text)"
        }.joined(separator: "\n\n")

        let request: [String: Any] = [
            "type": "start",
            "baseURL": config.baseURL.absoluteString,
            "apiKey": config.apiKey,
            "model": config.model,
            "input": conversation,
            "terminalContext": terminalContext,
            "allowsAutomaticCommands": allowsAutomaticCommands
        ]
        do {
            var requestData = try JSONSerialization.data(withJSONObject: request)
            requestData.append(0x0A)
            try inputPipe.fileHandleForWriting.write(contentsOf: requestData)
        } catch {
            process.terminate()
            throw AgentSDKBridgeError.protocolFailed(error.localizedDescription)
        }

        var finalOutput: String?
        do {
            for await line in lineStream {
                try Task.checkCancellation()
                let event = try JSONDecoder().decode(AgentSDKRuntimeEvent.self, from: line)
                switch event.type {
                case "tool_call":
                    guard let id = event.id, let command = event.command else {
                        throw AgentSDKBridgeError.protocolFailed("Agent runtime sent an incomplete tool call.")
                    }
                    let result = await onToolCall(command)
                    try Task.checkCancellation()
                    let reply = AgentSDKToolReply(type: "tool_result", id: id, result: result)
                    var data = try JSONEncoder().encode(reply)
                    data.append(0x0A)
                    try inputPipe.fileHandleForWriting.write(contentsOf: data)
                case "completed":
                    finalOutput = event.output
                    inputPipe.fileHandleForWriting.closeFile()
                    break
                case "error":
                    inputPipe.fileHandleForWriting.closeFile()
                    throw AgentSDKBridgeError.agentFailed(
                        event.message ?? "Agent runtime failed.",
                        statusCode: event.statusCode,
                        errorCode: event.errorCode
                    )
                default:
                    throw AgentSDKBridgeError.protocolFailed("Agent runtime sent an unknown event.")
                }
                if finalOutput != nil { break }
            }
        } catch {
            if process.isRunning { process.terminate() }
            inputPipe.fileHandleForWriting.closeFile()
            throw error
        }

        process.waitUntilExit()
        self.process = nil

        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            throw AgentSDKBridgeError.launchFailed("Node.js exited with status \(process.terminationStatus).")
        }
        guard let finalOutput, !finalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMProviderError.emptyResponse
        }
        return finalOutput
    }
}

private struct AgentSDKRuntimeEvent: Decodable {
    let type: String
    var id: String?
    var command: String?
    var output: String?
    var message: String?
    var statusCode: Int?
    var errorCode: String?
}

private struct AgentSDKToolReply: Encodable {
    let type: String
    let id: String
    let result: AgentSDKToolResult
}

private final class AgentSDKLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<newline))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines
    }

    func finish() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll(keepingCapacity: false) }
        return buffer
    }
}

private enum NodeRuntime {
    static func locateNode() throws -> URL {
        let home = NSHomeDirectory()
        var candidates = [
            ProcessInfo.processInfo.environment["TERMORA_NODE_PATH"],
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "\(home)/.local/share/mise/installs/node/latest/bin/node",
            "\(home)/.volta/bin/node",
            "\(home)/.nvm/current/bin/node",
            "/usr/bin/node"
        ].compactMap { $0 }

        if let nvmRoot = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node") {
            candidates.append(contentsOf: nvmRoot.sorted().reversed().map { "\(home)/.nvm/versions/node/\($0)/bin/node" })
        }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/node" })
        }

        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            guard FileManager.default.isExecutableFile(atPath: path), supportsNode22(at: path) else { continue }
            return URL(fileURLWithPath: path)
        }
        throw AgentSDKBridgeError.nodeUnavailable
    }

    static func environment(for nodeURL: URL) -> [String: String] {
        var environment: [String: String] = [
            "HOME": NSHomeDirectory(),
            "PATH": [nodeURL.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":"),
            "TERM": "dumb",
            "NO_COLOR": "1"
        ]
        for key in ["TMPDIR", "LANG", "LC_ALL"] {
            if let value = ProcessInfo.processInfo.environment[key] { environment[key] = value }
        }
        return environment
    }

    private static func supportsNode22(at path: String) -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  version.first == "v",
                  let major = Int(version.dropFirst().split(separator: ".").first ?? "") else {
                return false
            }
            return major >= 22
        } catch {
            return false
        }
    }
}

enum AgentSDKBridgeError: LocalizedError {
    case nodeUnavailable
    case runtimeNotBundled
    case launchFailed(String)
    case protocolFailed(String)
    case agentFailed(String, statusCode: Int?, errorCode: String?)

    var isUnsupportedToolCalling: Bool {
        guard case .agentFailed(let message, let statusCode, let errorCode) = self,
              statusCode == 400 else { return false }
        let text = "\(message) \(errorCode ?? "")".lowercased()
        let refersToTools = text.contains("tool") || text.contains("function call") || text.contains("function calling")
        let saysUnsupported = text.contains("unsupported") || text.contains("not support") || text.contains("not available")
        return refersToTools && saysUnsupported
    }

    var errorDescription: String? {
        switch self {
        case .nodeUnavailable:
            return "Termora Agent 需要 Node.js 22 或更新版本。请安装 Node.js，或设置 TERMORA_NODE_PATH 指向 node 可执行文件。"
        case .runtimeNotBundled:
            return "Agent runtime 未打包到 Termora.app，请重新构建应用。"
        case .launchFailed(let message):
            return "无法启动 Termora Agent：\(message)"
        case .protocolFailed(let message):
            return "Agent 通信失败：\(message)"
        case .agentFailed(let message, _, _):
            return "Agent 请求失败：\(message)"
        }
    }
}
