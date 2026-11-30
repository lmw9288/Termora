import Foundation
import NeuralTermCore
import Observation

public enum AIPreset: String, CaseIterable, Identifiable, Sendable {
    case ollama = "Ollama (本地)"
    case openai = "OpenAI"
    case deepseek = "DeepSeek"
    case custom = "自定义兼容接口"

    public var id: String { rawValue }

    public var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .openai: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .custom: return "http://127.0.0.1:1234/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .ollama: return "qwen2.5-coder:7b"
        case .openai: return "gpt-4o-mini"
        case .deepseek: return "deepseek-chat"
        case .custom: return "local-model"
        }
    }
}

@MainActor
@Observable
public final class AISettingsModel {
    private enum Keys {
        static let baseURL = "neuralterm.ai.baseURL"
        static let model = "neuralterm.ai.model"
        static let keychainAccount = "neuralterm.ai.apiKey"
    }

    public var baseURLString: String {
        didSet { UserDefaults.standard.set(baseURLString, forKey: Keys.baseURL) }
    }
    public var modelName: String {
        didSet { UserDefaults.standard.set(modelName, forKey: Keys.model) }
    }
    public var apiKey: String {
        didSet {
            if apiKey.isEmpty {
                keychain.delete(account: Keys.keychainAccount)
            } else {
                try? keychain.save(apiKey, account: Keys.keychainAccount)
            }
        }
    }

    private let keychain = KeychainStore()

    public init() {
        self.baseURLString = UserDefaults.standard.string(forKey: Keys.baseURL) ?? AIPreset.ollama.defaultBaseURL
        self.modelName = UserDefaults.standard.string(forKey: Keys.model) ?? AIPreset.ollama.defaultModel
        self.apiKey = keychain.read(account: Keys.keychainAccount) ?? ""
    }

    public func applyPreset(_ preset: AIPreset) {
        baseURLString = preset.defaultBaseURL
        modelName = preset.defaultModel
    }

    public func makeProvider() -> OpenAICompatibleProvider? {
        guard let url = URL(string: baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return OpenAICompatibleProvider(
            config: OpenAICompatibleConfig(
                baseURL: url,
                model: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                apiKey: apiKey
            )
        )
    }
}

@MainActor
@Observable
final class TerminalSessionController {
    let id = UUID()
    let emulator = TerminalEmulator(cols: 100, rows: 32)
    let blockStore = BlockStore()
    let settings: AISettingsModel

    var title: String = "NeuralTerm"
    var renderRevision: UInt64 = 0
    var scrollOffset: Int = 0
    var isRunning: Bool = false
    var lastExitCode: Int32?

    // AI Command Bar (Cmd+K)
    var isCommandBarOpen: Bool = false
    var aiPromptText: String = ""
    var generatedCommand: String = ""
    var isGeneratingCommand: Bool = false
    var aiErrorMessage: String?
    var lastRedactionCount: Int = 0

    // AI Error Diagnosis
    var diagnosingBlock: CommandBlock?
    var diagnosisOutput: String = ""
    var isDiagnosing: Bool = false

    private let pty = PTYSession()
    private let scanner = SemanticStreamScanner()
    private let contextBuilder = ContextBuilder()
    private var aiTask: Task<Void, Never>?
    private var hasStarted = false

    init(settings: AISettingsModel) {
        self.settings = settings
        emulator.onReply = { [weak pty] reply in
            pty?.write(reply)
        }
        emulator.onTitleChanged = { [weak self] newTitle in
            Task { @MainActor [weak self] in
                self?.title = newTitle.isEmpty ? "NeuralTerm" : newTitle
            }
        }
    }

    func startIfNeeded(cols: Int = 100, rows: Int = 32) {
        guard !hasStarted else { return }
        hasStarted = true
        launchShell(cols: cols, rows: rows)
    }

    func restartShell(cols: Int = 100, rows: Int = 32) {
        pty.terminate()
        blockStore.clear()
        scrollOffset = 0
        launchShell(cols: cols, rows: rows)
    }

    private func launchShell(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        do {
            isRunning = true
            lastExitCode = nil
            try pty.start(
                cols: UInt16(clamping: cols),
                rows: UInt16(clamping: rows),
                onOutput: { [weak self] data in
                    guard let self else { return }
                    self.emulator.feed(data)
                    let events = self.scanner.process(data)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !events.isEmpty {
                            self.blockStore.apply(events)
                        }
                        self.scrollOffset = 0
                        self.renderRevision &+= 1
                    }
                },
                onExit: { [weak self] code in
                    Task { @MainActor [weak self] in
                        self?.isRunning = false
                        self?.lastExitCode = code
                        self?.renderRevision &+= 1
                    }
                }
            )
        } catch {
            isRunning = false
            aiErrorMessage = error.localizedDescription
        }
    }

    func resize(cols: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        emulator.resize(cols: cols, rows: rows)
        pty.resize(
            cols: UInt16(clamping: cols),
            rows: UInt16(clamping: rows),
            pixelWidth: UInt16(clamping: pixelWidth),
            pixelHeight: UInt16(clamping: pixelHeight)
        )
        renderRevision &+= 1
    }

    func sendInput(_ string: String) {
        scrollOffset = 0
        pty.write(string)
    }

    func sendPaste(_ text: String) {
        scrollOffset = 0
        if emulator.isBracketedPasteMode {
            pty.write("\u{1B}[200~\(text)\u{1B}[201~")
        } else {
            pty.write(text)
        }
    }

    func scrollBy(lines delta: Int) {
        let snap = emulator.snapshot(scrollOffset: scrollOffset)
        guard !snap.isAlternateScreen else {
            scrollOffset = 0
            return
        }
        let next = min(max(0, scrollOffset + delta), snap.scrollbackCount)
        if next != scrollOffset {
            scrollOffset = next
            renderRevision &+= 1
        }
    }

    // MARK: - AI Flows

    func toggleCommandBar() {
        isCommandBarOpen.toggle()
        aiErrorMessage = nil
    }

    func generateCommand() {
        let prompt = aiPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard let provider = settings.makeProvider() else {
            aiErrorMessage = "无效的 LLM Base URL，请在设置中检查。"
            return
        }

        aiTask?.cancel()
        generatedCommand = ""
        aiErrorMessage = nil
        isGeneratingCommand = true

        let context = contextBuilder.build(
            currentDirectory: blockStore.currentDirectory,
            blocks: blockStore.blocks
        )
        lastRedactionCount = context.redactionCount

        aiTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await chunk in provider.streamCommandSuggestion(prompt: prompt, context: context) {
                    if case .delta(let text) = chunk {
                        self.generatedCommand += text
                    }
                }
                self.generatedCommand = Self.stripCodeFences(self.generatedCommand)
            } catch is CancellationError {
                // ignore
            } catch {
                self.aiErrorMessage = error.localizedDescription
            }
            self.isGeneratingCommand = false
        }
    }

    func insertGeneratedCommandIntoTerminal(execute: Bool = false) {
        let cmd = Self.stripCodeFences(generatedCommand).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        sendInput(execute ? "\(cmd)\r" : cmd)
        isCommandBarOpen = false
    }

    func diagnose(block: CommandBlock) {
        guard let provider = settings.makeProvider() else {
            aiErrorMessage = "无效的 LLM Base URL，请在设置中检查。"
            return
        }

        aiTask?.cancel()
        diagnosingBlock = block
        diagnosisOutput = ""
        aiErrorMessage = nil
        isDiagnosing = true

        let context = contextBuilder.build(
            currentDirectory: block.cwd,
            blocks: blockStore.blocks,
            targetBlock: block
        )
        lastRedactionCount = context.redactionCount

        aiTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await chunk in provider.streamDiagnosis(block: block, context: context) {
                    if case .delta(let text) = chunk {
                        self.diagnosisOutput += text
                    }
                }
            } catch is CancellationError {
                // ignore
            } catch {
                self.aiErrorMessage = error.localizedDescription
            }
            self.isDiagnosing = false
        }
    }

    func extractFirstCodeBlock(from markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
        var capturing = false
        var collected: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if capturing {
                    return collected.joined(separator: "\n")
                } else {
                    capturing = true
                    continue
                }
            }
            if capturing {
                collected.append(line)
            }
        }
        return nil
    }

    private static func stripCodeFences(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            let lines = s.components(separatedBy: .newlines)
            if lines.count >= 2 {
                let inner = lines.dropFirst().dropLast(lines.last?.trimmingCharacters(in: .whitespaces) == "```" ? 1 : 0)
                s = inner.joined(separator: "\n")
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
