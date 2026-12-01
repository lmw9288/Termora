import AppKit
import Foundation
import NeuralTermCore
import Observation

public enum AIPreset: String, CaseIterable, Identifiable, Sendable {
    case ollama = "Ollama (本地)"
    case openai = "OpenAI"
    case deepseek = "DeepSeek"
    case openrouter = "OpenRouter"
    case custom = "自定义兼容接口"

    public var id: String { rawValue }

    public var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .openai: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .custom: return "http://127.0.0.1:1234/v1"
        }
    }

    public var recommendedModels: [String] {
        switch self {
        case .ollama:
            return ["qwen2.5-coder:7b", "qwen2.5-coder:14b", "deepseek-r1:8b", "llama3.2:latest"]
        case .openai:
            return ["gpt-4o-mini", "gpt-4o", "o3-mini", "gpt-4.1-mini"]
        case .deepseek:
            return ["deepseek-chat", "deepseek-reasoner"]
        case .openrouter:
            return ["anthropic/claude-3.7-sonnet", "openai/gpt-4o-mini", "deepseek/deepseek-chat-v3-0324"]
        case .custom:
            return ["local-model"]
        }
    }

    public var defaultModel: String {
        recommendedModels[0]
    }
}

public struct AIProviderProfile: Identifiable, Codable, Equatable {
    public var id: UUID
    public var name: String
    public var baseURLString: String
    public var modelName: String
    public var presetID: String?
    public var discoveredModels: [DiscoveredModel]
}

@MainActor
@Observable
public final class AISettingsModel {
    private enum Keys {
        static let profiles = "neuralterm.ai.providerProfiles.v1"
        static let activeProfileID = "neuralterm.ai.activeProviderProfileID.v1"
        static let baseURL = "neuralterm.ai.baseURL"
        static let model = "neuralterm.ai.model"
        static let cachedModels = "neuralterm.ai.cachedModels"
        static let defaultRawMode = "neuralterm.terminal.defaultRawMode"
        static let autoRunReadOnly = "neuralterm.ai.autoRunReadOnly"
        static let fontSize = "neuralterm.terminal.fontSize"
        static let fontName = "neuralterm.terminal.fontName"
        static let themeID = "neuralterm.terminal.themeID"
        static let windowOpacity = "neuralterm.terminal.windowOpacity"
        static let keychainAccount = "neuralterm.ai.apiKey"
    }

    public private(set) var providerProfiles: [AIProviderProfile] {
        didSet { Self.persist(profiles: providerProfiles, activeProfileID: activeProfileID, defaults: .standard) }
    }
    public private(set) var activeProfileID: UUID {
        didSet { UserDefaults.standard.set(activeProfileID.uuidString, forKey: Keys.activeProfileID) }
    }

    public var activeProfileName: String {
        get { activeProfile.name }
        set { updateActiveProfile { $0.name = newValue } }
    }

    public var baseURLString: String {
        get { activeProfile.baseURLString }
        set {
            guard newValue != activeProfile.baseURLString else { return }
            modelRequestToken = UUID()
            connectionRequestToken = UUID()
            isLoadingModels = false
            isTestingConnection = false
            updateActiveProfile { $0.baseURLString = newValue }
        }
    }
    public var modelName: String {
        get { activeProfile.modelName }
        set {
            guard newValue != activeProfile.modelName else { return }
            connectionRequestToken = UUID()
            isTestingConnection = false
            updateActiveProfile { $0.modelName = newValue }
        }
    }
    public var apiKey: String {
        get { keychain.read(account: keychainAccount(for: activeProfileID)) ?? "" }
        set {
            guard newValue != apiKey else { return }
            modelRequestToken = UUID()
            connectionRequestToken = UUID()
            isLoadingModels = false
            isTestingConnection = false
            let account = keychainAccount(for: activeProfileID)
            if newValue.isEmpty {
                keychain.delete(account: account)
            } else {
                try? keychain.save(newValue, account: account)
            }
        }
    }
    public var discoveredModels: [DiscoveredModel] {
        get { activeProfile.discoveredModels }
        set { updateActiveProfile { $0.discoveredModels = newValue } }
    }

    public var fontSize: Double {
        didSet { UserDefaults.standard.set(fontSize, forKey: Keys.fontSize) }
    }
    public var fontName: String {
        didSet { UserDefaults.standard.set(fontName, forKey: Keys.fontName) }
    }
    public var selectedThemeID: String {
        didSet { UserDefaults.standard.set(selectedThemeID, forKey: Keys.themeID) }
    }
    public var windowOpacity: Double {
        didSet { UserDefaults.standard.set(windowOpacity, forKey: Keys.windowOpacity) }
    }
    public var activeTheme: TerminalTheme {
        TerminalTheme.theme(withID: selectedThemeID)
    }
    public var defaultRawMode: Bool {
        didSet { UserDefaults.standard.set(defaultRawMode, forKey: Keys.defaultRawMode) }
    }
    public var autoRunSafeReadOnlyInAgent: Bool {
        didSet { UserDefaults.standard.set(autoRunSafeReadOnlyInAgent, forKey: Keys.autoRunReadOnly) }
    }
    public var isLoadingModels: Bool = false
    public var modelFetchError: String?
    public var isTestingConnection: Bool = false
    public var connectionTestMessage: String?
    public var connectionTestSucceeded: Bool?

    private let keychain = KeychainStore()
    private var modelRequestToken = UUID()
    private var connectionRequestToken = UUID()

    private var activeProfile: AIProviderProfile {
        providerProfiles.first(where: { $0.id == activeProfileID }) ?? providerProfiles[0]
    }

    public init() {
        let defaults = UserDefaults.standard
        let keychain = KeychainStore()

        if let data = defaults.data(forKey: Keys.profiles),
           let savedProfiles = try? JSONDecoder().decode([AIProviderProfile].self, from: data),
           !savedProfiles.isEmpty {
            let selectedID = defaults.string(forKey: Keys.activeProfileID).flatMap(UUID.init(uuidString:))
            let profiles = Self.uniqueProfiles(savedProfiles)
            self.providerProfiles = profiles
            self.activeProfileID = profiles.first(where: { $0.id == selectedID })?.id ?? profiles[0].id
        } else {
            let legacyURL = defaults.string(forKey: Keys.baseURL) ?? AIPreset.ollama.defaultBaseURL
            let legacyModel = defaults.string(forKey: Keys.model) ?? AIPreset.ollama.defaultModel
            let legacyModels: [DiscoveredModel]
            if let data = defaults.data(forKey: Keys.cachedModels),
               let decoded = try? JSONDecoder().decode([DiscoveredModel].self, from: data) {
                legacyModels = decoded
            } else {
                legacyModels = []
            }

            let preset = Self.matchingPreset(for: legacyURL)
            let profileID = UUID()
            self.providerProfiles = [AIProviderProfile(
                id: profileID,
                name: preset?.rawValue ?? "默认配置",
                baseURLString: legacyURL,
                modelName: legacyModel,
                presetID: preset?.id,
                discoveredModels: legacyModels
            )]
            self.activeProfileID = profileID

            if let legacyAPIKey = keychain.read(account: Keys.keychainAccount), !legacyAPIKey.isEmpty {
                let account = Self.keychainAccount(for: profileID)
                try? keychain.save(legacyAPIKey, account: account)
                if keychain.read(account: account) == legacyAPIKey {
                    keychain.delete(account: Keys.keychainAccount)
                }
            }
        }

        self.defaultRawMode = UserDefaults.standard.bool(forKey: Keys.defaultRawMode)
        self.autoRunSafeReadOnlyInAgent = UserDefaults.standard.bool(forKey: Keys.autoRunReadOnly)
        let savedFontSize = UserDefaults.standard.double(forKey: Keys.fontSize)
        self.fontSize = savedFontSize > 8 ? savedFontSize : 13.5
        let availableFontNames = Set(TerminalFontSupport.options.map(\.postScriptName))
        let savedFontName = defaults.string(forKey: Keys.fontName)
        self.fontName = savedFontName.flatMap { availableFontNames.contains($0) ? $0 : nil }
            ?? TerminalFontSupport.defaultFontName
        self.selectedThemeID = UserDefaults.standard.string(forKey: Keys.themeID) ?? TerminalTheme.githubDark.id
        let savedOpacity = UserDefaults.standard.object(forKey: Keys.windowOpacity) as? Double
        self.windowOpacity = savedOpacity ?? 0.86
        Self.persist(profiles: self.providerProfiles, activeProfileID: self.activeProfileID, defaults: defaults)
    }

    public func selectProfile(_ id: UUID) {
        guard id != activeProfileID, providerProfiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        UserDefaults.standard.set(id.uuidString, forKey: Keys.activeProfileID)
        modelRequestToken = UUID()
        connectionRequestToken = UUID()
        isLoadingModels = false
        modelFetchError = nil
        isTestingConnection = false
        connectionTestMessage = nil
        connectionTestSucceeded = nil
        Task { await refreshModels() }
    }

    public func createProfile() {
        let number = (providerProfiles.filter { $0.name.hasPrefix("新建配置") }.count) + 1
        let profile = AIProviderProfile(
            id: UUID(),
            name: "新建配置 \(number)",
            baseURLString: AIPreset.custom.defaultBaseURL,
            modelName: AIPreset.custom.defaultModel,
            presetID: nil,
            discoveredModels: []
        )
        providerProfiles.append(profile)
        activeProfileID = profile.id
        UserDefaults.standard.set(profile.id.uuidString, forKey: Keys.activeProfileID)
        resetConnectionState()
    }

    public func deleteActiveProfile() {
        guard providerProfiles.count > 1 else { return }
        let removedID = activeProfileID
        keychain.delete(account: Self.keychainAccount(for: removedID))
        providerProfiles.removeAll { $0.id == removedID }
        activeProfileID = providerProfiles[0].id
        UserDefaults.standard.set(activeProfileID.uuidString, forKey: Keys.activeProfileID)
        resetConnectionState()
    }

    private func resetConnectionState() {
        modelRequestToken = UUID()
        connectionRequestToken = UUID()
        isLoadingModels = false
        modelFetchError = nil
        isTestingConnection = false
        connectionTestMessage = nil
        connectionTestSucceeded = nil
    }

    private func updateActiveProfile(_ update: (inout AIProviderProfile) -> Void) {
        guard let index = providerProfiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        update(&providerProfiles[index])
    }

    private static func persist(profiles: [AIProviderProfile], activeProfileID: UUID, defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Keys.profiles)
        }
        defaults.set(activeProfileID.uuidString, forKey: Keys.activeProfileID)
    }

    private static func uniqueProfiles(_ profiles: [AIProviderProfile]) -> [AIProviderProfile] {
        var ids = Set<UUID>()
        let unique = profiles.filter { ids.insert($0.id).inserted }
        return unique.isEmpty ? [AIProviderProfile(
            id: UUID(),
            name: AIPreset.ollama.rawValue,
            baseURLString: AIPreset.ollama.defaultBaseURL,
            modelName: AIPreset.ollama.defaultModel,
            presetID: AIPreset.ollama.id,
            discoveredModels: []
        )] : unique
    }

    private static func matchingPreset(for baseURL: String) -> AIPreset? {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return AIPreset.allCases.first { preset in
            guard let presetURL = URL(string: preset.defaultBaseURL) else { return false }
            return url.host?.lowercased() == presetURL.host?.lowercased()
                && (url.port ?? (url.scheme == "https" ? 443 : 80)) == (presetURL.port ?? (presetURL.scheme == "https" ? 443 : 80))
        }
    }

    private static func keychainAccount(for profileID: UUID) -> String {
        "neuralterm.ai.profile.\(profileID.uuidString.lowercased()).apiKey"
    }

    private func keychainAccount(for profileID: UUID) -> String {
        Self.keychainAccount(for: profileID)
    }

    public func adjustFontSize(delta: Double) {
        fontSize = min(24.0, max(10.0, fontSize + delta))
    }

    public func resetFontSize() {
        fontSize = 13.5
    }

    /// Ordered, deduplicated model IDs for Picker dropdowns (never empty).
    public var selectableModelIDs: [String] {
        var ids: [String] = []
        var seen = Set<String>()

        func appendUnique(_ id: String) {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { return }
            seen.insert(trimmed)
            ids.append(trimmed)
        }

        if !discoveredModels.isEmpty {
            for m in discoveredModels {
                appendUnique(m.id)
            }
        } else {
            let matchedPreset = AIPreset.allCases.first(where: { $0.id == activeProfile.presetID }) ?? .custom
            for m in matchedPreset.recommendedModels {
                appendUnique(m)
            }
        }

        appendUnique(modelName)
        return ids
    }

    public func applyPreset(_ preset: AIPreset) {
        if let existing = providerProfiles.first(where: { $0.presetID == preset.id }) {
            selectProfile(existing.id)
            return
        }

        let profile = AIProviderProfile(
            id: UUID(),
            name: preset.rawValue,
            baseURLString: preset.defaultBaseURL,
            modelName: preset.defaultModel,
            presetID: preset.id,
            discoveredModels: []
        )
        providerProfiles.append(profile)
        activeProfileID = profile.id
        UserDefaults.standard.set(profile.id.uuidString, forKey: Keys.activeProfileID)
        resetConnectionState()
        Task { await refreshModels() }
    }

    public func refreshModels() async {
        let profileID = activeProfileID
        let requestToken = UUID()
        modelRequestToken = requestToken
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else {
            modelFetchError = ModelDiscoveryError.invalidURL.localizedDescription
            isLoadingModels = false
            RuntimeLog.warning("ai.models.invalid_endpoint")
            return
        }

        let requestAPIKey = apiKey
        RuntimeLog.info("ai.models.refresh.started")
        isLoadingModels = true
        modelFetchError = nil
        do {
            let fetched = try await ModelDiscoveryService.fetchModels(baseURL: url, apiKey: requestAPIKey)
            guard modelRequestToken == requestToken,
                  activeProfileID == profileID,
                  baseURLString.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedURL,
                  apiKey == requestAPIKey else { return }
            discoveredModels = fetched
            if !fetched.isEmpty && !fetched.contains(where: { $0.id == modelName }) {
                modelName = fetched[0].id
            }
            RuntimeLog.info("ai.models.refresh.completed", fields: ["model_count": String(fetched.count)])
        } catch {
            guard modelRequestToken == requestToken, activeProfileID == profileID else { return }
            modelFetchError = error.localizedDescription
            RuntimeLog.error("ai.models.refresh.failed", fields: RuntimeLog.errorDetails(error))
        }
        if modelRequestToken == requestToken {
            isLoadingModels = false
        }
    }

    public func testConnection() async {
        let profileID = activeProfileID
        guard let provider = makeProvider() else {
            connectionTestSucceeded = false
            connectionTestMessage = "无效的 Base URL，请检查地址格式。"
            RuntimeLog.warning("ai.connection_test.invalid_endpoint")
            return
        }
        let requestToken = UUID()
        connectionRequestToken = requestToken
        RuntimeLog.info("ai.connection_test.started", fields: ["model": modelName])
        isTestingConnection = true
        connectionTestMessage = nil
        connectionTestSucceeded = nil
        do {
            let latencyMs = try await provider.testConnection()
            guard connectionRequestToken == requestToken, activeProfileID == profileID else { return }
            connectionTestSucceeded = true
            connectionTestMessage = "连接正常（首字响应 \(latencyMs) ms · \(modelName)）"
            RuntimeLog.info("ai.connection_test.completed", fields: [
                "model": modelName,
                "latency_ms": String(latencyMs)
            ])
        } catch {
            guard connectionRequestToken == requestToken, activeProfileID == profileID else { return }
            connectionTestSucceeded = false
            connectionTestMessage = error.localizedDescription
            RuntimeLog.error("ai.connection_test.failed", fields: RuntimeLog.errorDetails(error))
        }
        if connectionRequestToken == requestToken {
            isTestingConnection = false
        }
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
final class BlockDiagnosisState {
    var text: String = ""
    var isLoading: Bool = false
    var errorMessage: String?
    var redactionCount: Int = 0
}

@MainActor
@Observable
final class AIAssistantBlock: Identifiable {
    let id = UUID()
    let prompt: String
    let modelName: String
    let createdAt: Date
    var updatedAt: Date
    var responseText: String = ""
    var thinkingChars: Int = 0
    var isLoading: Bool = true
    var errorMessage: String?
    var redactionCount: Int = 0
    var observations: [OpenAICompatibleProvider.AgentObservation] = []
    var turns: [OpenAICompatibleProvider.AIConversationTurn] = []

    init(prompt: String, modelName: String, createdAt: Date = Date()) {
        self.prompt = prompt
        self.modelName = modelName
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }
}

@MainActor
@Observable
final class TerminalSessionController: Identifiable {
    let id = UUID()
    let emulator = TerminalEmulator(cols: 100, rows: 32)
    let blockStore: BlockStore
    let settings: AISettingsModel
    let bastionStore: BastionStore

    var title: String = "Termora"
    var renderRevision: UInt64 = 0
    var scrollOffset: Int = 0
    var isRunning: Bool = false
    var lastExitCode: Int32?

    /// User manual mode override + automatic passthrough detection (ssh / termios ECHO=0 / ICANON=0 / AltScreen).
    var isClassicRawMode: Bool
    var isAutoPassthroughActive: Bool = false
    var gitStatus: GitRepoStatus?

    // Bastion / JumpServer session state
    var activeBastionProfile: BastionProfile?
    var detectedBastionPrompt: BastionPromptKind?

    // Modern Bottom Input Editor State
    var inputText: String = "" {
        didSet {
            if inputText != oldValue {
                updateLiveCompletions()
            }
        }
    }
    var commandHistory: [String] = []
    var historyCursor: Int?
    var draftBeforeHistory: String = ""
    var completionSuggestions: [String] = []
    var ghostCompletionSuffix: String?

    // Inline # AI generation state (Block Mode)
    var isGeneratingInlineAI: Bool = false
    var inlineAIError: String?
    var lastRedactionCount: Int = 0

    // Raw / Bastion Mode Floating Cmd+K AI Overlay
    var isRawCommandOverlayOpen: Bool = false
    var rawAIPromptText: String = ""
    var rawGeneratedCommand: String = ""
    var rawConversation: [OpenAICompatibleProvider.AIConversationTurn] = []
    var rawLastSnapshottedScreen: String = ""
    var isGeneratingRawAI: Bool = false
    var rawAIError: String?

    // In-Terminal Search (Cmd+F)
    var isSearchBarOpen: Bool = false
    var searchQuery: String = ""
    var searchMatches: [TerminalSearchMatch] = []
    var activeSearchMatchIndex: Int = 0

    // Per-Block Inline Diagnosis & Feed AI Conversation Blocks
    var diagnoses: [UUID: BlockDiagnosisState] = [:]
    var aiBlocks: [AIAssistantBlock] = []
    var shouldOpenAISettings: Bool = false

    // Background completion attention indicator
    var hasUnreadCompletion: Bool = false
    var unreadCompletionFailed: Bool = false
    var onLongCommandFinished: ((Bool) -> Void)?

    private let pty = PTYSession()
    private let scanner = SemanticStreamScanner()
    private let contextBuilder = ContextBuilder()
    private let initialDirectory: String
    private var aiTask: Task<Void, Never>?
    private var activeAgentBridge: AgentSDKBridge?
    private var gitRefreshTask: Task<Void, Never>?
    private var hasStarted = false
    private var pendingAutoConnectBastion = false
    private var cachedPathCommands: [String] = []
    private var cachedSSHHosts: [String] = []
    private var cachedGitBranches: [String] = []

    // Multi-pane broadcast handlers (wired by WorkspaceStore when broadcast is enabled on a tab)
    var onBroadcastInput: ((String) -> Void)?
    var onBroadcastInterrupt: (() -> Void)?
    var onBroadcastPaste: ((String) -> Void)?

    init(
        settings: AISettingsModel,
        bastionStore: BastionStore,
        initialDirectory: String = NSHomeDirectory(),
        bastionProfile: BastionProfile? = nil
    ) {
        self.settings = settings
        self.bastionStore = bastionStore
        self.initialDirectory = initialDirectory
        self.activeBastionProfile = bastionProfile
        self.isClassicRawMode = settings.defaultRawMode || (bastionProfile != nil)
        self.pendingAutoConnectBastion = (bastionProfile != nil)
        self.blockStore = BlockStore(initialDirectory: initialDirectory)
        self.commandHistory = ShellEnvironmentHelper.loadZshHistory(limit: 200)

        emulator.onReply = { [weak pty] reply in
            pty?.write(reply)
        }
        emulator.onTitleChanged = { [weak self] newTitle in
            Task { @MainActor [weak self] in
                self?.title = newTitle.isEmpty ? "Termora" : newTitle
            }
        }
    }

    var shouldShowRawTerminal: Bool {
        isClassicRawMode || isAutoPassthroughActive || blockStore.isAlternateScreenActive
    }

    var isCommandCurrentlyExecuting: Bool {
        blockStore.activeBlock?.isRunning == true
    }

    var isInputAIMode: Bool {
        inputText.trimmingCharacters(in: .whitespaces).hasPrefix("#")
    }

    func startIfNeeded(cols: Int = 100, rows: Int = 32) {
        guard !hasStarted else { return }
        hasStarted = true
        launchShell(cols: cols, rows: rows)
        refreshGitStatus()
        loadCompletionCaches()
    }

    private func loadCompletionCaches() {
        cachedSSHHosts = SSHConfigParser.loadDefaultConfig().map(\.alias)
        Task { @MainActor [weak self] in
            let cmds = await ShellEnvironmentHelper.loadPathCommandsAsync()
            self?.cachedPathCommands = cmds
            self?.updateLiveCompletions()
        }
    }

    func restartShell(cols: Int = 100, rows: Int = 32) {
        RuntimeLog.info("shell.restart.requested", fields: ["remote": String(activeBastionProfile != nil)])
        pty.terminate()
        blockStore.clear()
        aiBlocks.removeAll()
        diagnoses.removeAll()
        detectedBastionPrompt = nil
        isAutoPassthroughActive = false
        scrollOffset = 0
        if activeBastionProfile != nil {
            pendingAutoConnectBastion = true
        }
        launchShell(cols: cols, rows: rows)
        refreshGitStatus()
    }

    func reconnectBastion() {
        guard let profile = activeBastionProfile else { return }
        RuntimeLog.info("bastion.reconnect.requested")
        detectedBastionPrompt = nil
        sendInput("\(profile.sshCommandLine)\r")
    }

    func shutdown() {
        aiTask?.cancel()
        cancelActiveAgentBridge()
        gitRefreshTask?.cancel()
        pty.terminate()
    }

    func cancelAI() {
        aiTask?.cancel()
        cancelActiveAgentBridge()
        aiTask = nil
        isGeneratingRawAI = false
        isGeneratingInlineAI = false
    }

    private func cancelActiveAgentBridge() {
        activeAgentBridge?.cancel()
        activeAgentBridge = nil
    }

    private func launchShell(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        do {
            isRunning = true
            lastExitCode = nil
            try pty.start(
                workingDirectory: initialDirectory,
                cols: UInt16(clamping: cols),
                rows: UInt16(clamping: rows),
                onOutput: { [weak self] data in
                    guard let self else { return }
                    let prevScrollback = self.emulator.currentScrollbackCount
                    self.emulator.feed(data)
                    let nextScrollback = self.emulator.currentScrollbackCount
                    let addedScrollback = max(0, nextScrollback - prevScrollback)
                    let events = self.scanner.process(data)
                    let termiosState = self.pty.queryTermiosState()
                    let screenTail = self.emulator.recentPlainText(maxLines: 8)

                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !events.isEmpty {
                            let prevDir = self.blockStore.currentDirectory
                            let wasRunning = self.isCommandCurrentlyExecuting
                            let finishedCandidate = self.blockStore.activeBlock
                            self.blockStore.apply(events)
                            if self.blockStore.currentDirectory != prevDir || (wasRunning && !self.isCommandCurrentlyExecuting) {
                                self.refreshGitStatus()
                            }
                            if wasRunning && !self.isCommandCurrentlyExecuting,
                               let started = finishedCandidate?.startedAt {
                                let elapsed = Date().timeIntervalSince(started)
                                let exitCode = finishedCandidate?.exitCode
                                RuntimeLog.info(
                                    exitCode.map { $0 == 0 ? "shell.command.completed" : "shell.command.failed" } ?? "shell.command.finished",
                                    fields: [
                                        "exit_code": exitCode.map(String.init) ?? "unknown",
                                        "duration_ms": String(Int(elapsed * 1_000)),
                                        "output_chars": String(finishedCandidate?.output.count ?? 0)
                                    ]
                                )
                                if elapsed >= 3.0 {
                                    self.onLongCommandFinished?(finishedCandidate?.isFailed == true)
                                }
                                if elapsed >= 5.0, !NSApp.isActive {
                                    NSApp.requestUserAttention(.informationalRequest)
                                }
                            }
                            if self.pendingAutoConnectBastion,
                               let profile = self.activeBastionProfile,
                               events.contains(.promptStart) || events.contains(.commandInputStart) {
                                self.pendingAutoConnectBastion = false
                                self.sendInput("\(profile.sshCommandLine)\r")
                            }
                        }
                        self.updatePassthroughAndBastionState(
                            termios: termiosState,
                            screenTail: screenTail
                        )
                        if self.scrollOffset > 0 {
                            self.scrollOffset = min(nextScrollback, self.scrollOffset + addedScrollback)
                        }
                        self.renderRevision &+= 1
                    }
                },
                onExit: { [weak self] code in
                    RuntimeLog.info("pty.exited", fields: ["exit_code": code.map(String.init) ?? "unknown"])
                    Task { @MainActor [weak self] in
                        self?.isRunning = false
                        self?.isAutoPassthroughActive = false
                        self?.lastExitCode = code
                        self?.renderRevision &+= 1
                    }
                }
            )
            RuntimeLog.info("pty.started", fields: ["remote": String(activeBastionProfile != nil)])

            if pendingAutoConnectBastion, let profile = activeBastionProfile {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard let self, self.pendingAutoConnectBastion else { return }
                    self.pendingAutoConnectBastion = false
                    self.sendInput("\(profile.sshCommandLine)\r")
                }
            }
        } catch {
            isRunning = false
            inlineAIError = error.localizedDescription
            RuntimeLog.error("pty.start.failed", fields: RuntimeLog.errorDetails(error))
        }
    }

    private func updatePassthroughAndBastionState(
        termios: (echo: Bool, canonical: Bool)?,
        screenTail: String
    ) {
        let activeBlock = blockStore.activeBlock
        let isRunningCmd = (activeBlock?.isRunning == true)

        let isInteractiveCommand: Bool = {
            guard isRunningCmd, let cmd = activeBlock?.command else { return false }
            return InteractiveCommandClassifier.isInteractiveOrRemote(cmd)
        }()

        // NOTE: zsh ZLE sets ECHO=0, ICANON=0 while waiting at an idle prompt.
        // Only inspect termios while an actual foreground command is running!
        let isInteractiveTermios: Bool = {
            guard isRunningCmd, let activeBlock, let termios else { return false }
            if !termios.echo {
                return true
            }
            let elapsed = Date().timeIntervalSince(activeBlock.startedAt)
            return !termios.canonical && elapsed >= 0.15
        }()

        let nextPassthrough = blockStore.isAlternateScreenActive || isInteractiveCommand || isInteractiveTermios
        if nextPassthrough != isAutoPassthroughActive {
            isAutoPassthroughActive = nextPassthrough
        }

        if shouldShowRawTerminal {
            detectedBastionPrompt = BastionPromptDetector.detect(in: screenTail)
        } else {
            detectedBastionPrompt = nil
        }
    }

    func toggleDisplayMode() {
        if shouldShowRawTerminal {
            isClassicRawMode = false
            isAutoPassthroughActive = false
        } else {
            isClassicRawMode = true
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

    func sendInput(_ string: String, propagateBroadcast: Bool = true) {
        scrollOffset = 0
        pty.write(string)
        if propagateBroadcast {
            onBroadcastInput?(string)
        }
    }

    func sendInterrupt(propagateBroadcast: Bool = true) {
        pty.write("\u{03}")
        if propagateBroadcast {
            onBroadcastInterrupt?()
        }
    }

    func sendPaste(_ text: String, propagateBroadcast: Bool = true) {
        scrollOffset = 0
        if emulator.isBracketedPasteMode {
            pty.write("\u{1B}[200~\(text)\u{1B}[201~")
        } else {
            pty.write(text)
        }
        if propagateBroadcast {
            onBroadcastPaste?(text)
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

    func scrollToBottom() {
        guard scrollOffset != 0 else { return }
        scrollOffset = 0
        renderRevision &+= 1
    }

    // MARK: - Bastion Helpers

    func currentMFACode() -> TOTPGenerator.Code? {
        guard let secret = bastionStore.bestAvailableTOTPSecret(preferredProfileID: activeBastionProfile?.id) else {
            return nil
        }
        return TOTPGenerator.generate(secretOrURI: secret)
    }

    func sendCurrentMFACode() {
        guard let code = currentMFACode() else { return }
        sendInput("\(code.digits)\r")
        detectedBastionPrompt = nil
    }

    func savedBastionPassword() -> String? {
        guard let id = activeBastionProfile?.id else { return nil }
        let pwd = bastionStore.password(for: id)
        return pwd.isEmpty ? nil : pwd
    }

    func sendSavedBastionPassword() {
        guard let pwd = savedBastionPassword() else { return }
        sendInput("\(pwd)\r")
        detectedBastionPrompt = nil
    }

    // MARK: - Search (Cmd+F)

    func updateSearch(query: String) {
        searchQuery = query
        searchMatches = emulator.search(query: query)
        activeSearchMatchIndex = searchMatches.isEmpty ? 0 : searchMatches.count - 1
        jumpToActiveSearchMatch()
    }

    func nextSearchMatch(forward: Bool) {
        guard !searchMatches.isEmpty else { return }
        if forward {
            activeSearchMatchIndex = (activeSearchMatchIndex + 1) % searchMatches.count
        } else {
            activeSearchMatchIndex = (activeSearchMatchIndex - 1 + searchMatches.count) % searchMatches.count
        }
        jumpToActiveSearchMatch()
    }

    func closeSearch() {
        isSearchBarOpen = false
        searchQuery = ""
        searchMatches = []
        renderRevision &+= 1
    }

    private func jumpToActiveSearchMatch() {
        guard searchMatches.indices.contains(activeSearchMatchIndex) else {
            renderRevision &+= 1
            return
        }
        scrollOffset = searchMatches[activeSearchMatchIndex].requiredScrollOffset
        renderRevision &+= 1
    }

    // MARK: - Modern Input Editor Actions

    func submitInputEditor() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            sendInput("\r")
            return
        }

        inlineAIError = nil
        completionSuggestions.removeAll()

        if trimmed.hasPrefix("#") {
            let nlPrompt = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !nlPrompt.isEmpty {
                inputText = ""
                historyCursor = nil
                draftBeforeHistory = ""
                generateInlineCommand(from: nlPrompt)
            }
            return
        }

        executeShellCommand(inputText)
        inputText = ""
        historyCursor = nil
        draftBeforeHistory = ""
    }

    func executeShellCommand(_ rawCommand: String) {
        let cmd = rawCommand.trimmingCharacters(in: .newlines)
        guard !cmd.isEmpty else { return }
        if cmd == "clear" {
            blockStore.clear()
            aiBlocks.removeAll()
        }
        if commandHistory.last != cmd {
            commandHistory.append(cmd)
        }
        if InteractiveCommandClassifier.isInteractiveOrRemote(cmd) {
            isAutoPassthroughActive = true
        }
        sendInput("\(cmd)\r")
    }

    func navigateHistory(up: Bool) {
        guard !commandHistory.isEmpty else { return }
        if up {
            if let cursor = historyCursor {
                if cursor > 0 {
                    historyCursor = cursor - 1
                    inputText = commandHistory[cursor - 1]
                }
            } else {
                draftBeforeHistory = inputText
                historyCursor = commandHistory.count - 1
                inputText = commandHistory[commandHistory.count - 1]
            }
        } else {
            guard let cursor = historyCursor else { return }
            if cursor + 1 < commandHistory.count {
                historyCursor = cursor + 1
                inputText = commandHistory[cursor + 1]
            } else {
                historyCursor = nil
                inputText = draftBeforeHistory
            }
        }
    }

    func updateLiveCompletions() {
        guard !shouldShowRawTerminal,
              !isInputAIMode,
              historyCursor == nil,
              !inputText.trimmingCharacters(in: .whitespaces).isEmpty else {
            ghostCompletionSuffix = nil
            completionSuggestions = []
            return
        }
        let result = ShellEnvironmentHelper.liveSuggestions(
            for: inputText,
            cwd: blockStore.currentDirectory,
            history: commandHistory,
            pathCommands: cachedPathCommands,
            sshHosts: cachedSSHHosts,
            gitBranches: cachedGitBranches
        )
        ghostCompletionSuffix = result.ghostSuffix
        completionSuggestions = result.candidates
    }

    @discardableResult
    func acceptGhostCompletion() -> Bool {
        guard let ghost = ghostCompletionSuffix, !ghost.isEmpty else { return false }
        inputText += ghost
        dismissCompletions()
        return true
    }

    func dismissCompletions() {
        ghostCompletionSuffix = nil
        completionSuggestions = []
    }

    func triggerTabCompletion() {
        updateLiveCompletions()
        let matches = completionSuggestions
        if matches.count == 1, let only = matches.first {
            applyCompletion(only)
            return
        }
        if matches.count > 1 {
            let currentToken = inputText.last == " "
                ? ""
                : (inputText.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? "")
            let common = Self.longestCommonPrefix(matches)
            if common.count > currentToken.count {
                applyCompletion(common, appendSpaceIfCommand: false)
                updateLiveCompletions()
            }
            return
        }
        _ = acceptGhostCompletion()
    }

    private static func longestCommonPrefix(_ strings: [String]) -> String {
        guard var prefix = strings.first else { return "" }
        for s in strings.dropFirst() {
            while !s.hasPrefix(prefix) {
                if prefix.isEmpty { return "" }
                prefix.removeLast()
            }
        }
        return prefix
    }

    func applyCompletion(_ completedToken: String, appendSpaceIfCommand: Bool = true) {
        if inputText.last == " " {
            inputText += completedToken
        } else {
            var parts = inputText.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            if parts.isEmpty {
                inputText = completedToken
            } else {
                parts[parts.count - 1] = completedToken
                inputText = parts.joined(separator: " ")
            }
        }
        if appendSpaceIfCommand && !completedToken.hasSuffix("/") && !inputText.hasSuffix(" ") {
            if inputText.split(separator: " ", omittingEmptySubsequences: true).count == 1 {
                inputText += " "
            }
        }
        dismissCompletions()
    }

    func activateAIHelper() {
        if shouldShowRawTerminal {
            isRawCommandOverlayOpen.toggle()
            rawAIError = nil
        } else {
            if !inputText.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                inputText = "# " + inputText
            }
        }
    }

    func toggleInputAIMode() {
        if shouldShowRawTerminal {
            isRawCommandOverlayOpen.toggle()
            rawAIError = nil
        } else if isInputAIMode {
            let trimmed = inputText.drop(while: { $0 == " " || $0 == "#" })
            inputText = String(trimmed)
        } else {
            inputText = "# " + inputText
        }
    }

    // MARK: - AI Flows

    func generateInlineCommand(from prompt: String) {
        let aiBlock = AIAssistantBlock(prompt: prompt, modelName: settings.modelName)
        aiBlock.turns = [
            OpenAICompatibleProvider.AIConversationTurn(role: "user", text: prompt)
        ]
        aiBlocks.append(aiBlock)

        guard let provider = settings.makeProvider() else {
            aiBlock.isLoading = false
            aiBlock.errorMessage = "无效的 LLM Base URL，请点击「AI 设置」检查。"
            inlineAIError = aiBlock.errorMessage
            return
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        isGeneratingInlineAI = true
        inlineAIError = nil

        aiTask = Task { [weak self] in
            await self?.executeConversationTurn(for: aiBlock, provider: provider)
            self?.isGeneratingInlineAI = false
        }
    }

    func continueAgentFollowUp(for aiBlock: AIAssistantBlock, followUp: String) {
        let trimmed = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let provider = settings.makeProvider() else {
            aiBlock.errorMessage = "无效的 LLM Base URL，请点击「AI 设置」检查。"
            return
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        if aiBlock.turns.isEmpty {
            aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "user", text: aiBlock.prompt))
            if !aiBlock.responseText.isEmpty {
                aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "assistant", text: aiBlock.responseText))
            }
        }
        aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "user", text: trimmed))
        aiBlock.updatedAt = Date()
        aiBlock.isLoading = true
        aiBlock.errorMessage = nil
        aiBlock.thinkingChars = 0

        aiTask = Task { [weak self] in
            await self?.executeConversationTurn(for: aiBlock, provider: provider)
        }
    }

    func extractSuggestedCommand(from response: String) -> String? {
        if let fenced = extractFirstCodeBlock(from: response) {
            let trimmed = fenced.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let cleaned = Self.stripCodeFencesAndThink(response).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.components(separatedBy: .newlines).count <= 4 else {
            return nil
        }
        return cleaned
    }

    func dismissAIBlock(_ id: UUID) {
        aiBlocks.removeAll { $0.id == id }
    }

    func clearTerminal() {
        if shouldShowRawTerminal {
            sendInput("\u{0C}")
        } else {
            blockStore.clear()
            aiBlocks.removeAll()
        }
    }

    func askAIWithSelection(_ selectedText: String) {
        let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if shouldShowRawTerminal {
            rawAIPromptText = "解释或排查这段选中内容：\n\(trimmed.prefix(1200))"
            isRawCommandOverlayOpen = true
            rawAIError = nil
            generateRawScreenCommand()
        } else {
            generateInlineCommand(from: "解释或解决以下输出：\n\(trimmed.prefix(1200))")
        }
    }

    /// Executes a suggested command in the live zsh PTY, captures its exit code and output,
    /// and feeds the observation back into the AI Agent for the next diagnostic step.
    func runAgentStep(for aiBlock: AIAssistantBlock, command: String) {
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCmd.isEmpty else { return }
        RuntimeLog.info("agent.step.started", fields: ["observation_count": String(aiBlock.observations.count)])
        guard let provider = settings.makeProvider() else {
            aiBlock.errorMessage = "无效的 LLM Base URL，请点击「AI 设置」检查。"
            RuntimeLog.warning("agent.step.invalid_endpoint")
            return
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        aiBlock.isLoading = true
        aiBlock.errorMessage = nil
        aiBlock.responseText = "正在执行 `$ \(cleanCmd)` …"

        let baselineBlockCount = blockStore.blocks.count
        executeShellCommand(cleanCmd)

        aiTask = Task { [weak self] in
            guard let self else { return }

            // Wait for the executed CommandBlock to finish (up to 25 seconds)
            var capturedBlock: CommandBlock?
            for _ in 0..<250 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                if self.blockStore.blocks.count > baselineBlockCount,
                   let latest = self.blockStore.blocks.last,
                   !latest.isRunning {
                    capturedBlock = latest
                    break
                }
            }

            let redactor = SecretRedactor()
            let rawOut = capturedBlock?.output ?? self.emulator.recentPlainText(maxLines: 60)
            let boundedOut = String(rawOut.suffix(4_000))
            let redacted = redactor.redact(boundedOut)
            aiBlock.redactionCount += redacted.redactionCount

            aiBlock.observations.append(
                OpenAICompatibleProvider.AgentObservation(
                    command: cleanCmd,
                    exitCode: capturedBlock?.exitCode,
                    output: redacted.text
                )
            )

            let observationMsg = """
            已执行命令 `$ \(cleanCmd)`（退出码: \(capturedBlock?.exitCode.map(String.init) ?? "未知")），输出如下：
            ```
            \(redacted.text)
            ```
            请基于上述结果继续分析，或给出下一步建议。
            """
            if aiBlock.turns.isEmpty {
                aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "user", text: aiBlock.prompt))
                if !aiBlock.responseText.isEmpty && !aiBlock.responseText.hasPrefix("正在执行") {
                    aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "assistant", text: aiBlock.responseText))
                }
            }
            aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(role: "user", text: observationMsg))
            aiBlock.updatedAt = Date()
            aiBlock.thinkingChars = 0

            await self.executeConversationTurn(for: aiBlock, provider: provider)
        }
    }

    private func executeConversationTurn(
        for aiBlock: AIAssistantBlock,
        provider: OpenAICompatibleProvider
    ) async {
        let runStartedAt = Date()
        let context = contextBuilder.build(
            currentDirectory: blockStore.currentDirectory,
            gitStatus: gitStatus,
            blocks: blockStore.blocks
        )
        aiBlock.redactionCount += context.redactionCount
        lastRedactionCount = aiBlock.redactionCount

        let assistantTurnID = UUID()
        aiBlock.turns.append(OpenAICompatibleProvider.AIConversationTurn(id: assistantTurnID, role: "assistant", text: ""))
        let assistantIdx = aiBlock.turns.count - 1

        let bridge = AgentSDKBridge()
        activeAgentBridge = bridge
        do {
            let promptTurns = Array(aiBlock.turns.dropLast())
            let contextText = makeAgentTerminalContext(context, aiBlock: aiBlock)
            RuntimeLog.info("agent.run.started", fields: [
                "model": provider.config.model,
                "turn_count": String(promptTurns.count),
                "remote": String(activeBastionProfile != nil),
                "safe_readonly_autorun": String(settings.autoRunSafeReadOnlyInAgent)
            ])
            let sdkOutput: String
            var usedCompatibilityMode = false
            do {
                sdkOutput = try await bridge.run(
                    config: provider.config,
                    turns: promptTurns,
                    terminalContext: contextText,
                    onToolCall: { [weak self] command in
                        guard let self else {
                            return AgentSDKToolResult(
                                executed: false,
                                output: "Termora terminal session is no longer available.",
                                requiresApproval: true
                            )
                        }
                        return await self.handleAgentToolCall(command, for: aiBlock)
                    }
                )
            } catch let error as AgentSDKBridgeError where error.isUnsupportedToolCalling {
                usedCompatibilityMode = true
                RuntimeLog.warning("agent.compatibility_fallback", fields: ["model": provider.config.model])
                aiBlock.responseText = "当前模型不支持工具调用，正在切换兼容模式…"
                sdkOutput = try await streamCompatibilityConversation(
                    turns: promptTurns,
                    provider: provider,
                    context: context,
                    aiBlock: aiBlock,
                    assistantIdx: assistantIdx
                )
            }
            if activeAgentBridge === bridge { activeAgentBridge = nil }
            let rawFinalText = sdkOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = usedCompatibilityMode && !rawFinalText.isEmpty
                ? "当前模型不支持工具调用，已切换兼容模式。\n\n\(rawFinalText)"
                : rawFinalText
            if !finalText.isEmpty {
                aiBlock.responseText = finalText
                aiBlock.updatedAt = Date()
                if aiBlock.turns.indices.contains(assistantIdx) {
                    aiBlock.turns[assistantIdx].text = finalText
                }
                aiBlock.isLoading = false
                RuntimeLog.info("agent.run.completed", fields: [
                    "model": provider.config.model,
                    "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000)),
                    "response_chars": String(finalText.count),
                    "tool_calls": String(aiBlock.observations.count),
                    "compatibility_mode": String(usedCompatibilityMode)
                ])

                // Optional safe auto-run for read-only commands (capped at 3 automatic steps)
                if settings.autoRunSafeReadOnlyInAgent,
                   aiBlock.observations.count < 3,
                   let cmd = extractSuggestedCommand(from: finalText),
                   let safeCommand = SafeCommandClassifier.normalizedReadOnlyCommand(cmd),
                   !aiBlock.observations.contains(where: { $0.command == safeCommand }) {
                    runAgentStep(for: aiBlock, command: safeCommand)
                }
                return
            } else {
                aiBlock.turns.removeAll { $0.id == assistantTurnID }
                aiBlock.errorMessage = LLMProviderError.emptyResponse.localizedDescription
                RuntimeLog.error("agent.run.empty_response", fields: [
                    "model": provider.config.model,
                    "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                ])
            }
        } catch is CancellationError {
            if activeAgentBridge === bridge { activeAgentBridge = nil }
            aiBlock.turns.removeAll { $0.id == assistantTurnID && $0.text.isEmpty }
            aiBlock.errorMessage = "已取消"
            RuntimeLog.warning("agent.run.cancelled", fields: ["model": provider.config.model])
        } catch {
            if activeAgentBridge === bridge { activeAgentBridge = nil }
            aiBlock.turns.removeAll { $0.id == assistantTurnID && $0.text.isEmpty }
            aiBlock.errorMessage = SecretRedactor().redact(error.localizedDescription).text
            var fields = RuntimeLog.errorDetails(error)
            fields["model"] = provider.config.model
            fields["duration_ms"] = String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
            RuntimeLog.error("agent.run.failed", fields: fields)
        }
        aiBlock.isLoading = false
    }

    private func streamCompatibilityConversation(
        turns: [OpenAICompatibleProvider.AIConversationTurn],
        provider: OpenAICompatibleProvider,
        context: TerminalAIContext,
        aiBlock: AIAssistantBlock,
        assistantIdx: Int
    ) async throws -> String {
        var accumulated = ""
        for try await chunk in provider.streamConversation(turns: turns, context: context, isRemoteScreen: false) {
            switch chunk {
            case .thinking(let text):
                aiBlock.thinkingChars += text.count
            case .delta(let text):
                accumulated += text
                let cleaned = Self.stripThinkOnly(accumulated)
                aiBlock.responseText = cleaned
                aiBlock.updatedAt = Date()
                if aiBlock.turns.indices.contains(assistantIdx) {
                    aiBlock.turns[assistantIdx].text = cleaned
                }
            case .completed:
                break
            }
        }
        return Self.stripThinkOnly(accumulated)
    }

    private func makeAgentTerminalContext(_ context: TerminalAIContext, aiBlock: AIAssistantBlock) -> String {
        let gitLine = context.gitStatus.map { "\($0.branch)\($0.isDirty ? " (dirty)" : "")" } ?? "none"
        let recentCommands = context.recentBlocks.map { block in
            let exitCode = block.exitCode.map(String.init) ?? "running/unknown"
            return "$ \(block.command) (exit \(exitCode))\n\(block.output)"
        }.joined(separator: "\n\n")
        let screen = SecretRedactor().redact(emulator.recentPlainText(maxLines: 45))
        aiBlock.redactionCount += screen.redactionCount
        lastRedactionCount += screen.redactionCount
        let text = """
        CWD: \(context.currentDirectory)
        Git: \(gitLine)

        Recent commands:
        \(recentCommands.isEmpty ? "(none)" : recentCommands)

        Current terminal screen:
        \(screen.text)
        """
        return String(text.suffix(12_000))
    }

    private func handleAgentToolCall(_ rawCommand: String, for aiBlock: AIAssistantBlock) async -> AgentSDKToolResult {
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.count <= 2_000 else {
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": "empty_or_too_long"])
            return AgentSDKToolResult(
                executed: false,
                output: "Command is empty or exceeds Termora's 2,000-character limit. Present a shorter command for the user to approve.",
                requiresApproval: true
            )
        }
        guard !InteractiveCommandClassifier.isInteractiveOrRemote(command) else {
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": "interactive_or_remote"])
            return AgentSDKToolResult(
                executed: false,
                output: "This command may start an interactive or remote shell, so Termora did not execute it through the Agent tool. Present it as a command for the user to review and run manually.",
                requiresApproval: true
            )
        }
        guard blockStore.activeBlock == nil else {
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": "terminal_busy"])
            return AgentSDKToolResult(
                executed: false,
                output: "A terminal command is already running. Do not retry; present the command for the user to run after the terminal is idle.",
                requiresApproval: true
            )
        }

        guard settings.autoRunSafeReadOnlyInAgent,
              aiBlock.observations.count < 3,
              let safeCommand = SafeCommandClassifier.normalizedReadOnlyCommand(command),
              !aiBlock.observations.contains(where: { $0.command == safeCommand }) else {
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": "approval_required_or_step_limit"])
            return AgentSDKToolResult(
                executed: false,
                output: "Termora did not execute this command. It requires user approval in the AI card, or automatic read-only execution is disabled. Do not retry it; include the command in one fenced sh code block so the user can review and approve it.",
                requiresApproval: true
            )
        }

        let baselineBlockCount = blockStore.blocks.count
        RuntimeLog.info("agent.tool.approved", fields: ["observation_count": String(aiBlock.observations.count)])
        executeShellCommand(safeCommand)
        for _ in 0..<250 {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled {
                RuntimeLog.warning("agent.tool.cancelled")
                return AgentSDKToolResult(
                    executed: false,
                    output: "Agent run was cancelled while waiting for terminal output.",
                    requiresApproval: false
                )
            }
            if blockStore.blocks.count > baselineBlockCount,
               let latest = blockStore.blocks.last,
               !latest.isRunning {
                return recordAgentToolObservation(safeCommand, block: latest, fallbackOutput: nil, aiBlock: aiBlock)
            }
        }
        return recordAgentToolObservation(
            safeCommand,
            block: nil,
            fallbackOutput: emulator.recentPlainText(maxLines: 60),
            aiBlock: aiBlock
        )
    }

    private func recordAgentToolObservation(
        _ command: String,
        block: CommandBlock?,
        fallbackOutput: String?,
        aiBlock: AIAssistantBlock
    ) -> AgentSDKToolResult {
        let redacted = SecretRedactor().redact(String((block?.output ?? fallbackOutput ?? "").suffix(4_000)))
        aiBlock.redactionCount += redacted.redactionCount
        lastRedactionCount = aiBlock.redactionCount
        let exitCode = block?.exitCode
        aiBlock.observations.append(
            OpenAICompatibleProvider.AgentObservation(command: command, exitCode: exitCode, output: redacted.text)
        )
        aiBlock.updatedAt = Date()
        RuntimeLog.info("agent.tool.completed", fields: [
            "exit_code": exitCode.map(String.init) ?? "unknown",
            "output_chars": String(redacted.text.count),
            "redacted_count": String(redacted.redactionCount)
        ])
        return AgentSDKToolResult(
            executed: true,
            output: redacted.text.isEmpty ? "(no output)" : redacted.text,
            exitCode: exitCode.map(Int.init),
            requiresApproval: false
        )
    }

    /// Streams multi-turn conversation using live screen + scrollback context inside SSH / JumpServer / Raw mode.
    func generateRawScreenCommand() {
        let prompt = rawAIPromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard let provider = settings.makeProvider() else {
            rawAIError = "无效的 LLM Base URL，请点击右上角模型设置检查。"
            RuntimeLog.warning("ai.remote.invalid_endpoint")
            return
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        rawAIPromptText = ""
        rawAIError = nil
        isGeneratingRawAI = true

        let screenSnapshotText = emulator.recentPlainText(maxLines: 90)
        let redactor = SecretRedactor()
        let redactedScreen = redactor.redact(screenSnapshotText)
        lastRedactionCount = redactedScreen.redactionCount

        let attachedScreen: String? = (redactedScreen.text != rawLastSnapshottedScreen) ? redactedScreen.text : nil
        let runStartedAt = Date()
        RuntimeLog.info("ai.remote.run.started", fields: [
            "model": provider.config.model,
            "turn_count": String(rawConversation.count),
            "screen_attached": String(attachedScreen != nil),
            "redacted_count": String(redactedScreen.redactionCount)
        ])
        if attachedScreen != nil {
            rawLastSnapshottedScreen = redactedScreen.text
        }

        rawConversation.append(
            OpenAICompatibleProvider.AIConversationTurn(
                role: "user",
                text: prompt,
                screenContext: attachedScreen
            )
        )
        let assistantID = UUID()
        rawConversation.append(
            OpenAICompatibleProvider.AIConversationTurn(id: assistantID, role: "assistant", text: "")
        )
        let assistantIndex = rawConversation.count - 1
        rawGeneratedCommand = ""

        let context = contextBuilder.build(
            currentDirectory: activeBastionProfile?.host ?? blockStore.currentDirectory,
            gitStatus: activeBastionProfile == nil ? gitStatus : nil,
            blocks: []
        )

        aiTask = Task { [weak self] in
            guard let self else { return }
            var accumulated = ""
            var thinkingBuffer = ""
            do {
                let historyForAPI = Array(self.rawConversation.dropLast())
                for try await chunk in provider.streamConversation(
                    turns: historyForAPI,
                    context: context,
                    isRemoteScreen: true
                ) {
                    switch chunk {
                    case .thinking(let t):
                        thinkingBuffer += t
                        if accumulated.isEmpty {
                            let placeholder = "思考中…（\(thinkingBuffer.count) 字）"
                            self.rawGeneratedCommand = placeholder
                            if self.rawConversation.indices.contains(assistantIndex) {
                                self.rawConversation[assistantIndex].text = placeholder
                            }
                        }
                    case .delta(let text):
                        accumulated += text
                        let cleaned = Self.stripThinkOnly(accumulated)
                        self.rawGeneratedCommand = cleaned
                        if self.rawConversation.indices.contains(assistantIndex) {
                            self.rawConversation[assistantIndex].text = cleaned
                        }
                    case .completed:
                        break
                    }
                }
                let finalText = Self.stripThinkOnly(accumulated).trimmingCharacters(in: .whitespacesAndNewlines)
                if !finalText.isEmpty {
                    self.rawGeneratedCommand = finalText
                    if self.rawConversation.indices.contains(assistantIndex) {
                        self.rawConversation[assistantIndex].text = finalText
                    }
                    RuntimeLog.info("ai.remote.run.completed", fields: [
                        "model": provider.config.model,
                        "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000)),
                        "response_chars": String(finalText.count)
                    ])
                } else {
                    self.rawConversation.removeAll { $0.id == assistantID }
                    self.rawGeneratedCommand = ""
                    self.rawAIError = LLMProviderError.emptyResponse.localizedDescription
                    RuntimeLog.error("ai.remote.run.empty_response", fields: [
                        "model": provider.config.model,
                        "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                    ])
                }
            } catch is CancellationError {
                self.rawConversation.removeAll { $0.id == assistantID && ($0.text.isEmpty || $0.text.hasPrefix("思考中…")) }
                RuntimeLog.warning("ai.remote.run.cancelled", fields: ["model": provider.config.model])
            } catch {
                self.rawConversation.removeAll { $0.id == assistantID && ($0.text.isEmpty || $0.text.hasPrefix("思考中…")) }
                self.rawGeneratedCommand = ""
                self.rawAIError = error.localizedDescription
                var fields = RuntimeLog.errorDetails(error)
                fields["model"] = provider.config.model
                fields["duration_ms"] = String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                RuntimeLog.error("ai.remote.run.failed", fields: fields)
            }
            self.isGeneratingRawAI = false
        }
    }

    func clearRawConversation() {
        aiTask?.cancel()
        cancelActiveAgentBridge()
        isGeneratingRawAI = false
        rawConversation.removeAll()
        rawGeneratedCommand = ""
        rawLastSnapshottedScreen = ""
        rawAIError = nil
    }

    var extractedRawCommand: String? {
        if let fenced = extractSuggestedCommand(from: rawGeneratedCommand) {
            return fenced
        }
        let cleaned = Self.stripCodeFences(rawGeneratedCommand).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("\n"),
              !cleaned.hasPrefix("思考中…") else {
            return nil
        }
        return cleaned
    }

    func typeRawGeneratedCommand(command: String? = nil, execute: Bool) {
        guard let cmd = (command ?? extractedRawCommand)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cmd.isEmpty else { return }
        sendInput(execute ? "\(cmd)\r" : cmd)
        isRawCommandOverlayOpen = false
    }

    func diagnose(block: CommandBlock) {
        guard let provider = settings.makeProvider() else {
            let state = BlockDiagnosisState()
            state.errorMessage = "无效的 LLM Base URL，请在设置中检查。"
            diagnoses[block.id] = state
            RuntimeLog.warning("ai.diagnosis.invalid_endpoint")
            return
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        let state = BlockDiagnosisState()
        state.isLoading = true
        diagnoses[block.id] = state

        let context = contextBuilder.build(
            currentDirectory: block.cwd,
            gitStatus: gitStatus,
            blocks: blockStore.blocks,
            targetBlock: block
        )
        state.redactionCount = context.redactionCount
        let runStartedAt = Date()
        RuntimeLog.info("ai.diagnosis.started", fields: [
            "model": provider.config.model,
            "context_redacted_count": String(context.redactionCount)
        ])

        aiTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await chunk in provider.streamDiagnosis(block: block, context: context) {
                    switch chunk {
                    case .thinking:
                        if state.text.isEmpty {
                            state.text = "思考中…"
                        }
                    case .delta(let text):
                        if state.text == "思考中…" {
                            state.text = ""
                        }
                        state.text += text
                    case .completed:
                        break
                    }
                }
                RuntimeLog.info("ai.diagnosis.completed", fields: [
                    "model": provider.config.model,
                    "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000)),
                    "response_chars": String(state.text.count)
                ])
            } catch is CancellationError {
                RuntimeLog.warning("ai.diagnosis.cancelled", fields: ["model": provider.config.model])
            } catch {
                state.errorMessage = error.localizedDescription
                var fields = RuntimeLog.errorDetails(error)
                fields["model"] = provider.config.model
                fields["duration_ms"] = String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                RuntimeLog.error("ai.diagnosis.failed", fields: fields)
            }
            state.isLoading = false
        }
    }

    func dismissDiagnosis(for blockID: UUID) {
        diagnoses.removeValue(forKey: blockID)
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

    private func refreshGitStatus() {
        let cwd = blockStore.currentDirectory
        gitRefreshTask?.cancel()
        gitRefreshTask = Task { [weak self] in
            async let status = ShellEnvironmentHelper.inspectGitStatus(in: cwd)
            async let branches = ShellEnvironmentHelper.inspectGitBranches(in: cwd)
            let (resolvedStatus, resolvedBranches) = await (status, branches)
            guard !Task.isCancelled else { return }
            self?.gitStatus = resolvedStatus
            self?.cachedGitBranches = resolvedBranches
        }
    }

    private static func stripThinkOnly(_ raw: String) -> String {
        if let endThink = raw.range(of: "</think>") {
            return String(raw[endThink.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<think>") {
            return ""
        }
        return raw
    }

    private static func stripCodeFencesAndThink(_ raw: String) -> String {
        var s = raw
        if let endThink = s.range(of: "</think>") {
            s = String(s[endThink.upperBound...])
        } else if s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<think>") {
            return ""
        }
        return stripCodeFences(s)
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

    /// Exports chronological command blocks, outputs, inline diagnoses, and AI responses as Markdown.
    func exportSessionAsMarkdown() -> String {
        enum ExportItem {
            case block(CommandBlock)
            case ai(AIAssistantBlock)
            var date: Date {
                switch self {
                case .block(let b): return b.startedAt
                case .ai(let a): return a.createdAt
                }
            }
        }

        let df = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# Termora 会话记录")
        lines.append("")
        lines.append("- **导出时间**: \(df.string(from: Date()))")
        lines.append("- **当前目录**: `\(blockStore.currentDirectory)`")
        if let profile = activeBastionProfile {
            lines.append("- **堡垒机**: \(profile.name) (`\(profile.username)@\(profile.host):\(profile.port)`)")
        }
        lines.append("")

        let timeline = (blockStore.blocks.map { ExportItem.block($0) } + aiBlocks.map { ExportItem.ai($0) })
            .sorted { $0.date < $1.date }

        if timeline.isEmpty {
            let rawText = emulator.recentPlainText(maxLines: 120)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawText.isEmpty {
                lines.append("## 终端屏幕快照")
                lines.append("")
                lines.append("```text")
                lines.append(rawText)
                lines.append("```")
            }
            return lines.joined(separator: "\n")
        }

        for item in timeline {
            switch item {
            case .block(let b):
                let cmd = b.command.isEmpty ? "(command)" : b.command
                lines.append("## `❯ \(cmd)`")
                var meta = ["- **目录**: `\(b.cwd)`"]
                if let dur = b.duration {
                    meta.append("**耗时**: `\(String(format: "%.2fs", dur))`")
                }
                if let code = b.exitCode {
                    meta.append("**退出码**: `\(code)`")
                }
                lines.append(meta.joined(separator: " | "))
                lines.append("")
                let cleanOut = b.output.trimmingCharacters(in: .newlines)
                if !cleanOut.isEmpty {
                    lines.append("```text")
                    lines.append(cleanOut)
                    lines.append("```")
                    lines.append("")
                }
                if let diag = diagnoses[b.id] {
                    let diagText = diag.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !diagText.isEmpty {
                        lines.append("> **AI 诊断**")
                        lines.append(">")
                        for diagLine in diagText.components(separatedBy: .newlines) {
                            lines.append("> \(diagLine)")
                        }
                        lines.append("")
                    }
                }

            case .ai(let a):
                lines.append("### AI 助手（\(a.modelName)）")
                lines.append("")
                lines.append("> \(a.prompt)")
                lines.append("")
                if !a.responseText.isEmpty {
                    lines.append(a.responseText)
                    lines.append("")
                }
                if !a.observations.isEmpty {
                    lines.append("**已执行观察步骤 (\(a.observations.count))**:")
                    lines.append("")
                    for obs in a.observations {
                        lines.append("- `\(obs.command)` (`exit \(obs.exitCode)`)")
                    }
                    lines.append("")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
