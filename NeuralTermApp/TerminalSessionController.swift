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
        static let autoOperateInAgent = "neuralterm.ai.autoOperateInAgent"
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
    public var autoOperateInAgent: Bool {
        didSet { UserDefaults.standard.set(autoOperateInAgent, forKey: Keys.autoOperateInAgent) }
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

        // Command mode now defaults to the passthrough terminal for every new
        // session. The setting remains available for opt-in changes later.
        self.defaultRawMode = true
        self.autoRunSafeReadOnlyInAgent = defaults.object(forKey: Keys.autoRunReadOnly) as? Bool ?? true
        self.autoOperateInAgent = defaults.object(forKey: Keys.autoOperateInAgent) as? Bool ?? false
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
    var observationTurnIndexes: [UUID: Int] = [:]
    var linkedCommandBlockIDs: Set<UUID> = []
    var pendingCommand: String?
    var allowsAutomaticCommands = false
    var turns: [OpenAICompatibleProvider.AIConversationTurn] = []

    init(prompt: String, modelName: String, createdAt: Date = Date()) {
        self.prompt = prompt
        self.modelName = modelName
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    func appendObservation(
        _ observation: OpenAICompatibleProvider.AgentObservation,
        turnText: String,
        beforePendingAssistant: Bool = false
    ) {
        let observationIndex = observations.count
        observations.append(observation)

        let turn = OpenAICompatibleProvider.AIConversationTurn(role: "user", text: turnText)
        observationTurnIndexes[turn.id] = observationIndex
        if beforePendingAssistant,
           let assistantIndex = turns.lastIndex(where: { $0.role == "assistant" && $0.text.isEmpty }) {
            turns.insert(turn, at: assistantIndex)
        } else {
            turns.append(turn)
        }
    }
}

private struct RawAgentCommandExecutionSnapshot {
    let observation: OpenAICompatibleProvider.AgentObservation
    let completed: Bool
    let linkedCommandBlockID: UUID?
}

struct RawShellCommandTurn: Identifiable, Sendable, Equatable {
    let id: UUID
    let command: String
    let output: String
    let completed: Bool
    let createdAt: Date

    init(command: String, output: String, completed: Bool, createdAt: Date = Date()) {
        id = UUID()
        self.command = command
        self.output = output
        self.completed = completed
        self.createdAt = createdAt
    }
}

struct ArchivedAIConversation: Identifiable, Equatable {
    let id: UUID
    var title: String
    var startedAt: Date
    var endedAt: Date
    var turns: [OpenAICompatibleProvider.AIConversationTurn]

    init(id: UUID = UUID(), title: String, startedAt: Date, endedAt: Date, turns: [OpenAICompatibleProvider.AIConversationTurn]) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.turns = turns
    }
}

@MainActor
@Observable
final class TerminalSessionController: Identifiable {
    private static let maximumAutomaticAgentCommands = 12
    private static let remoteCommandCompletions = [
        "apt", "apt-get", "apt-cache", "awk", "bash", "blkid", "cat", "cd", "chmod", "chown", "cp",
        "crontab", "curl", "df", "diff", "dig", "dpkg", "du", "find", "free", "git", "grep", "head",
        "hostname", "htop", "ifconfig", "ip", "journalctl", "jq", "less", "ln", "ls", "lsblk", "lscpu",
        "lsmem", "lsmod", "lsof", "lspci", "lsusb", "man", "mkdir", "mount", "mv", "nc", "netstat",
        "nslookup", "openssl", "ping", "pip", "pip3", "ps", "python", "python3", "pwd", "readlink", "rpm",
        "rsync", "scp", "sed", "service", "ss", "stat", "su", "sudo", "systemctl", "tail", "tar", "top",
        "traceroute", "tree", "uname", "unzip", "uptime", "vim", "wc", "wget", "whoami", "which", "yum"
    ]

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
    var isClassicRawMode: Bool {
        didSet { updateLiveCompletions() }
    }
    var isAutoPassthroughActive: Bool = false {
        didSet {
            if oldValue != isAutoPassthroughActive { updateLiveCompletions() }
        }
    }
    var gitStatus: GitRepoStatus?

    // Bastion / JumpServer session state
    var activeBastionProfile: BastionProfile? {
        didSet { updateLiveCompletions() }
    }
    var detectedBastionPrompt: BastionPromptKind?
    private(set) var isRemoteShellPromptVisible = false

    // Modern Bottom Input Editor State
    var inputText: String = "" {
        didSet {
            if inputText != oldValue {
                updateLiveCompletions()
            }
        }
    }
    var inputEditorFocusRevision = 0
    @ObservationIgnored weak var inputEditorResponder: NSTextView?
    @ObservationIgnored weak var terminalCanvasResponder: NSView?
    var commandHistory: [String] = []
    var historyCursor: Int?
    var draftBeforeHistory: String = ""
    var completionSuggestions: [String] = []
    var ghostCompletionSuffix: String?

    // Legacy Block feed state retained for older timelines; command mode is passthrough.
    var isGeneratingInlineAI: Bool = false
    var inlineAIError: String?
    var lastRedactionCount: Int = 0

    // Raw / Bastion Mode Floating Cmd+K AI Overlay
    var isRawCommandOverlayOpen: Bool = false
    var rawAIPromptText: String = ""
    var rawGeneratedCommand: String = ""
    var rawConversation: [OpenAICompatibleProvider.AIConversationTurn] = [] {
        didSet {
            if rawConversation != oldValue {
                onRawConversationChanged?()
            }
        }
    }
    var rawShellCommandTurns: [RawShellCommandTurn] = []
    var archivedRawConversations: [ArchivedAIConversation] = []
    var onRawConversationChanged: (() -> Void)?
    var rawLastSnapshottedScreen: String = ""
    var isGeneratingRawAI: Bool = false
    var rawAIError: String?

    // In-Terminal Search (Cmd+F)
    var isSearchBarOpen: Bool = false
    var searchQuery: String = ""
    var searchMatches: [TerminalSearchMatch] = []
    var activeSearchMatchIndex: Int = 0

    // Command-block navigation mirrors shell-prompt navigation in other terminals.
    var selectedCommandBlockID: UUID?
    var commandBlockNavigationRevision: Int = 0

    // Per-Block Inline Diagnosis & Feed AI Conversation Blocks
    var diagnoses: [UUID: BlockDiagnosisState] = [:]
    var aiBlocks: [AIAssistantBlock] = []
    var shouldOpenAISettings: Bool = false

    // Background completion attention indicator
    var hasUnreadCompletion: Bool = false
    var unreadCompletionFailed: Bool = false
    var isGeneratingSessionTitle: Bool = false
    var onLongCommandFinished: ((Bool) -> Void)?
    var onSessionTitleGenerated: ((String, Bool) -> Void)?

    private let pty = PTYSession()
    private let scanner = SemanticStreamScanner()
    private let contextBuilder = ContextBuilder()
    private let initialDirectory: String
    private var aiTask: Task<Void, Never>?
    private var activeAgentBridge: AgentSDKBridge?
    private var gitRefreshTask: Task<Void, Never>?
    private var hasStarted = false
    var isStarted: Bool { hasStarted }
    private var didRequestAutomaticTitle = false
    private var automaticTitleTask: Task<Void, Never>?
    private var activeSessionTitleRequestID: UUID?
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
        emulator.onColorQuery = { [weak self] index in
            guard let self else { return nil }
            let theme = self.settings.activeTheme
            let paletteIndex = index & 0x0F
            guard theme.ansi16.indices.contains(paletteIndex) else { return nil }
            return theme.ansi16[paletteIndex]
        }
        emulator.onThemeQuery = { [weak self] kind in
            guard let self else { return nil }
            let theme = self.settings.activeTheme
            switch kind {
            case 0: return theme.foreground
            case 1: return theme.background
            default: return theme.cursor
            }
        }
        emulator.onColorQuery = { [weak self] index in
            guard let self else { return nil }
            let theme = self.settings.activeTheme
            let paletteIndex = index & 0x0F
            guard theme.ansi16.indices.contains(paletteIndex) else { return nil }
            return theme.ansi16[paletteIndex]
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

    var shouldShowUnifiedTimeline: Bool {
        !shouldShowRawTerminal
    }

    var isRemoteShellContext: Bool {
        if activeBastionProfile != nil { return true }
        guard let command = blockStore.activeBlock?.command else { return false }
        return InteractiveCommandClassifier.isRemoteCommand(command)
    }

    var shouldRouteTerminalTypingToInputEditor: Bool {
        isRemoteShellContext
            && isRemoteShellPromptVisible
            && detectedBastionPrompt == nil
            && !blockStore.isAlternateScreenActive
    }

    func requestInputEditorFocus() {
        inputEditorFocusRevision &+= 1
        // Focus the actual NSTextView in the mouse event. A SwiftUI state update
        // followed by an async makeFirstResponder races with the next key event,
        // sending the first typed characters to the remote PTY instead.
        if let inputEditorResponder, let window = inputEditorResponder.window {
            window.makeFirstResponder(inputEditorResponder)
        }
    }

    var isCommandCurrentlyExecuting: Bool {
        blockStore.activeBlock?.isRunning == true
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
        selectedCommandBlockID = nil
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
        automaticTitleTask?.cancel()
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

                    // PTYSession delivers chunks on one serial I/O queue. Enqueue
                    // them on the main queue in that same order so output bytes
                    // cannot be applied after OSC 133;D has already closed the
                    // command block (which would discard the response).
                    DispatchQueue.main.async { @MainActor [weak self] in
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
                                let completedBlock = finishedCandidate.flatMap { candidate in
                                    self.blockStore.blocks.first { $0.id == candidate.id }
                                }
                                if let completedBlock {
                                    self.requestAutomaticSessionTitle(from: completedBlock)
                                }
                                let elapsed = Date().timeIntervalSince(started)
                                let exitCode = completedBlock?.exitCode
                                RuntimeLog.info(
                                    exitCode.map { $0 == 0 ? "shell.command.completed" : "shell.command.failed" } ?? "shell.command.finished",
                                    fields: [
                                        "exit_code": exitCode.map(String.init) ?? "unknown",
                                        "duration_ms": String(Int(elapsed * 1_000)),
                                        "output_chars": String(completedBlock?.output.count ?? 0)
                                    ]
                                )
                                if elapsed >= 3.0 {
                                    self.onLongCommandFinished?(completedBlock?.isFailed == true)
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
                    DispatchQueue.main.async { @MainActor [weak self] in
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
        isRemoteShellPromptVisible = activeBastionProfile != nil
            && Self.containsRemoteShellPrompt(in: screenTail)
    }

    private static func containsRemoteShellPrompt(in screenTail: String) -> Bool {
        for line in screenTail.components(separatedBy: .newlines).reversed() {
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            guard let suffix = candidate.last, suffix == "$" || suffix == "#" else { return false }
            let promptBody = candidate.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            return promptBody.isEmpty
                || promptBody.contains("@")
                || promptBody.contains(":")
                || promptBody.hasPrefix("[")
        }
        return false
    }

    func resize(cols: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        emulator.pixelWidth = pixelWidth
        emulator.pixelHeight = pixelHeight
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
        let text = ClipboardText.normalizedLineEndings(text)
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

        let command = (trimmed == "!" || trimmed.hasPrefix("! "))
            ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : inputText
        executeShellCommand(command)
        inputText = ""
        historyCursor = nil
        draftBeforeHistory = ""
    }

    func executeShellCommand(_ rawCommand: String, capturesRawResponse: Bool = true) {
        let cmd = rawCommand.trimmingCharacters(in: .newlines)
        guard !cmd.isEmpty else { return }
        let shouldCaptureRawResponse = capturesRawResponse
            && shouldShowRawTerminal
            && !isAutoPassthroughActive
            && !blockStore.isAlternateScreenActive
            && detectedBastionPrompt == nil
            && cmd != "clear"
            && !InteractiveCommandClassifier.isInteractiveOrRemote(cmd)
        let terminalTextBefore = shouldCaptureRawResponse ? emulator.recentPlainText(maxLines: 100) : ""
        let renderRevisionBefore = renderRevision
        let previousBlockIDs = Set(blockStore.blocks.map(\.id))
        selectedCommandBlockID = nil
        if cmd == "clear" {
            blockStore.clear()
            aiBlocks.removeAll()
            rawShellCommandTurns.removeAll()
        }
        if commandHistory.last != cmd {
            commandHistory.append(cmd)
        }
        if shouldShowRawTerminal, InteractiveCommandClassifier.isInteractiveOrRemote(cmd) {
            isAutoPassthroughActive = true
        }
        sendInput("\(cmd)\r")
        RuntimeLog.info("shell.command.dispatched", fields: [
            "command_chars": String(cmd.count),
            "pty_running": String(isRunning),
            "remote": String(activeBastionProfile != nil)
        ])
        if shouldCaptureRawResponse {
            Task { @MainActor [weak self] in
                await self?.captureRawShellResponse(
                    command: cmd,
                    textBefore: terminalTextBefore,
                    revisionBefore: renderRevisionBefore,
                    previousBlockIDs: previousBlockIDs
                )
            }
        }
    }

    private func captureRawShellResponse(
        command: String,
        textBefore: String,
        revisionBefore: UInt64,
        previousBlockIDs: Set<UUID>
    ) async {
        var lastRevision = revisionBefore
        var lastOutputAt: Date?
        let startedAt = Date()

        for _ in 0..<450 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }

            let trackedBlock = blockStore.blocks.last { block in
                !previousBlockIDs.contains(block.id)
                    && block.command.trimmingCharacters(in: .whitespacesAndNewlines) == command
            }
            if let trackedBlock, !trackedBlock.isRunning {
                return
            }

            if renderRevision != lastRevision {
                lastRevision = renderRevision
                lastOutputAt = Date()
            }

            guard trackedBlock == nil,
                  let lastOutputAt,
                  Date().timeIntervalSince(lastOutputAt) >= 1.25,
                  Date().timeIntervalSince(startedAt) >= 1.5 else {
                continue
            }

            let currentText = emulator.recentPlainText(maxLines: 100)
            guard Self.terminalReturnedToPrompt(currentText, after: textBefore) else { continue }
            appendRawShellTurn(command: command, textBefore: textBefore, currentText: currentText, completed: true)
            return
        }

        let currentText = emulator.recentPlainText(maxLines: 100)
        appendRawShellTurn(command: command, textBefore: textBefore, currentText: currentText, completed: false)
    }

    private func appendRawShellTurn(command: String, textBefore: String, currentText: String, completed: Bool) {
        let delta = Self.terminalTextDelta(from: textBefore, to: currentText)
        let redacted = SecretRedactor().redact(String(delta.suffix(8_000)))
        lastRedactionCount = redacted.redactionCount
        rawShellCommandTurns.append(
            RawShellCommandTurn(
                command: command,
                output: redacted.text.isEmpty ? "（终端没有可读取的文本输出）" : redacted.text,
                completed: completed
            )
        )
    }

    private static func terminalReturnedToPrompt(_ text: String, after previousText: String) -> Bool {
        let delta = terminalTextDelta(from: previousText, to: text)
        guard !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let lastLine = text.split(whereSeparator: \.isNewline).last else {
            return false
        }
        let promptLine = lastLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["Opt>", ">", "$", "#", "%", "❯"].contains(promptLine) { return true }
        return promptLine.range(of: #"(?:@[^\s:]+:[^\n]*|[\w.-]+)[#$%>❯]$"#, options: .regularExpression) != nil
    }

    func navigateCommandBlock(older: Bool) {
        let blocks = blockStore.blocks
        guard !blocks.isEmpty else { return }

        let currentIndex = selectedCommandBlockID.flatMap { selectedID in
            blocks.firstIndex(where: { $0.id == selectedID })
        }
        let targetIndex: Int
        if let currentIndex {
            targetIndex = min(max(currentIndex + (older ? -1 : 1), 0), blocks.count - 1)
        } else {
            targetIndex = blocks.count - 1
        }

        selectedCommandBlockID = blocks[targetIndex].id
        commandBlockNavigationRevision &+= 1
    }

    @discardableResult
    func navigateHistory(up: Bool) -> Bool {
        guard !commandHistory.isEmpty else { return false }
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
            guard let cursor = historyCursor else { return false }
            if cursor + 1 < commandHistory.count {
                historyCursor = cursor + 1
                inputText = commandHistory[cursor + 1]
            } else {
                historyCursor = nil
                inputText = draftBeforeHistory
            }
        }
        return true
    }

    func updateLiveCompletions() {
        guard historyCursor == nil,
              !inputText.trimmingCharacters(in: .whitespaces).isEmpty else {
            ghostCompletionSuffix = nil
            completionSuggestions = []
            return
        }

        if isRemoteShellContext {
            let prefix = inputText.trimmingCharacters(in: .whitespaces)
            guard detectedBastionPrompt == nil,
                  !prefix.contains(where: \.isWhitespace),
                  !prefix.contains("/"),
                  !prefix.hasPrefix("."),
                  !prefix.hasPrefix("~"),
                  prefix.count >= 2 else {
                ghostCompletionSuffix = nil
                completionSuggestions = []
                return
            }
            ghostCompletionSuffix = nil
            completionSuggestions = Self.remoteCommandCompletions
                .filter { $0.hasPrefix(prefix.lowercased()) && $0 != prefix }
                .prefix(10)
                .map { $0 }
            return
        }

        guard !shouldShowRawTerminal else {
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
        isRawCommandOverlayOpen = true
    }

    // MARK: - AI Flows

    func generateInlineCommand(from prompt: String) {
        let aiBlock = AIAssistantBlock(prompt: prompt, modelName: settings.modelName)
        aiBlock.allowsAutomaticCommands = settings.autoOperateInAgent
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
        let visibleResponse = Self.stripThinkOnly(response)
        if let fenced = extractFirstShellCodeBlock(from: visibleResponse) {
            let trimmed = fenced.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        if !visibleResponse.contains("```"),
           let inlineCommand = Self.firstInlineCodeSpan(in: visibleResponse),
           Self.looksLikeShellCommand(inlineCommand) {
            return inlineCommand
        }

        let cleaned = Self.stripCodeFencesAndThink(visibleResponse)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned.components(separatedBy: .newlines).count == 1,
              Self.looksLikeShellCommand(cleaned) else {
            return nil
        }
        return cleaned
    }

    private func extractFirstShellCodeBlock(from markdown: String) -> String? {
        var language: String?
        var collected: [String] = []

        for line in markdown.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            guard trimmedLine.hasPrefix("```") else {
                if language != nil { collected.append(line) }
                continue
            }

            if let openedLanguage = language {
                let command = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.isShellCodeLanguage(openedLanguage) ||
                    (openedLanguage.isEmpty && Self.looksLikeShellCommand(command)) {
                    return command.isEmpty ? nil : command
                }
                language = nil
                collected.removeAll(keepingCapacity: true)
            } else {
                let info = String(trimmedLine.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                language = info.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased() ?? ""
                collected.removeAll(keepingCapacity: true)
            }
        }

        return nil
    }

    private static func isShellCodeLanguage(_ language: String) -> Bool {
        ["sh", "bash", "zsh", "shell"].contains(language)
    }

    private static func firstInlineCodeSpan(in text: String) -> String? {
        let spans = text.components(separatedBy: "`")
        guard spans.count > 2 else { return nil }

        for index in stride(from: 1, to: spans.count, by: 2) {
            let candidate = spans[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if looksLikeShellCommand(candidate) { return candidate }
        }
        return nil
    }

    private static func looksLikeShellCommand(_ text: String) -> Bool {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty,
              command.count <= 2_048,
              !command.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else {
            return false
        }

        if SafeCommandClassifier.normalizedReadOnlyCommand(command) != nil { return true }

        let promptlessCommand: String
        if command.hasPrefix("$ ") || command.hasPrefix("% ") || command.hasPrefix("❯ ") {
            promptlessCommand = String(command.dropFirst(2))
        } else {
            promptlessCommand = command
        }
        let executable = promptlessCommand.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard !executable.isEmpty else { return false }

        let basename = executable.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
        let commonCommands: Set<String> = [
            "awk", "brew", "bun", "cargo", "cat", "cd", "chmod", "chown", "cmake", "command", "cp", "curl",
            "docker", "du", "echo", "env", "find", "fish", "git", "go", "grep", "helm", "htop", "ip",
            "journalctl", "jq", "kill", "killall", "kubectl", "ln", "locate", "lsof", "make", "mkdir", "mv",
            "nc", "netstat", "node", "npm", "npx", "openssl", "pgrep", "ping", "pip", "pip3", "pnpm", "ps",
            "python", "python3", "redis-cli", "rm", "rsync", "scp", "sed", "service", "sh", "sleep", "sort",
            "ssh", "sudo", "systemctl", "tail", "tar", "tee", "terraform", "time", "top", "touch", "tr",
            "uname", "uniq", "unset", "unzip", "uv", "vi", "vim", "wc", "wget", "which", "whoami", "xargs",
            "yarn", "zsh"
        ]

        return commonCommands.contains(basename) || executable.hasPrefix("./") || executable.hasPrefix("/") || executable.hasPrefix("~/")
    }

    func dismissAIBlock(_ id: UUID) {
        aiBlocks.removeAll { $0.id == id }
    }

    func clearTerminal() {
        if shouldShowRawTerminal {
            sendInput("\u{0C}")
        } else {
            selectedCommandBlockID = nil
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

    func regenerateSessionTitle() {
        var sections: [String] = ["当前目录：\(blockStore.currentDirectory)"]
        let context = contextBuilder.build(
            currentDirectory: blockStore.currentDirectory,
            blocks: blockStore.blocks.filter { !$0.isRunning },
            recentLimit: 6
        )

        if !context.recentBlocks.isEmpty {
            let commands = context.recentBlocks.map { block in
                let output = String(block.output.suffix(700))
                return "命令：\(block.command)\n结果：\(output)"
            }
            sections.append("最近的终端命令：\n\(commands.joined(separator: "\n\n"))")
        }

        let completedAIBlocks = aiBlocks.filter { !$0.isLoading && !$0.responseText.isEmpty }.suffix(3)
        if !completedAIBlocks.isEmpty {
            let conversations = completedAIBlocks.map { block in
                "用户目标：\(block.prompt)\nAI 回复：\(String(block.responseText.suffix(900)))"
            }
            sections.append("最近的 AI 对话：\n\(conversations.joined(separator: "\n\n"))")
        }

        if !rawConversation.isEmpty {
            let turns = rawConversation.suffix(8).map { turn in
                "\(turn.role == "user" ? "用户" : "AI")：\(String(turn.text.suffix(700)))"
            }
            sections.append("最近的终端 AI 对话：\n\(turns.joined(separator: "\n"))")
        }

        let visibleTerminal = emulator.recentPlainText(maxLines: 8).trimmingCharacters(in: .whitespacesAndNewlines)
        if !visibleTerminal.isEmpty {
            sections.append("当前终端内容：\n\(visibleTerminal)")
        }

        requestAutomaticSessionTitle(
            sections.joined(separator: "\n\n"),
            reason: "manual",
            redactionCount: context.redactionCount,
            allowsRegeneration: true
        )
    }

    private func requestAutomaticSessionTitle(
        _ context: String,
        reason: String,
        redactionCount: Int = 0,
        allowsRegeneration: Bool = false
    ) {
        guard (allowsRegeneration || !didRequestAutomaticTitle),
              let provider = settings.makeProvider() else { return }
        let redactedContext = SecretRedactor().redact(String(context.prefix(5_000)))
        guard !redactedContext.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        if !allowsRegeneration {
            didRequestAutomaticTitle = true
        }
        automaticTitleTask?.cancel()
        let requestID = UUID()
        activeSessionTitleRequestID = requestID
        isGeneratingSessionTitle = true
        RuntimeLog.info("workspace.session_title.started", fields: [
            "model": provider.config.model,
            "reason": reason,
            "redacted_count": String(redactionCount + redactedContext.redactionCount)
        ])

        let systemPrompt = """
        你负责为 Termora 终端会话生成侧边栏标题。根据给出的用户目标、命令和结果概括当前会话主题。
        只输出一个简短标题，不要引号、编号、解释或句末标点。优先使用简洁中文，长度控制在 3 到 12 个汉字；英文标题不超过 24 个字符。
        信息不足时，按命令的用途起名。不要输出命令本身，除非它就是明确的任务名称。
        """
        automaticTitleTask = Task { [weak self] in
            defer {
                if let self, self.activeSessionTitleRequestID == requestID {
                    self.isGeneratingSessionTitle = false
                }
            }
            var generated = ""
            do {
                for try await chunk in provider.streamText(
                    systemPrompt: systemPrompt,
                    userPrompt: redactedContext.text
                ) {
                    try Task.checkCancellation()
                    if case .delta(let text) = chunk {
                        generated += text
                    }
                }

                guard let self else { return }
                guard !Task.isCancelled, self.activeSessionTitleRequestID == requestID else { return }
                guard let title = Self.normalizedAutomaticSessionTitle(generated) else {
                    RuntimeLog.warning("workspace.session_title.empty", fields: ["model": provider.config.model])
                    return
                }
                self.onSessionTitleGenerated?(title, allowsRegeneration)
                RuntimeLog.info("workspace.session_title.completed", fields: [
                    "model": provider.config.model,
                    "title_length": String(title.count)
                ])
            } catch is CancellationError {
                RuntimeLog.info("workspace.session_title.cancelled")
            } catch {
                RuntimeLog.warning("workspace.session_title.failed", fields: RuntimeLog.errorDetails(error))
            }
        }
    }

    private func requestAutomaticSessionTitle(from block: CommandBlock) {
        let command = block.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let executable = command.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        guard !command.isEmpty,
              !["clear", "date", "history", "ls", "pwd", "whoami"].contains(executable),
              aiBlocks.allSatisfy({ !$0.isLoading }) else { return }

        let context = contextBuilder.build(
            currentDirectory: block.cwd,
            blocks: [block],
            targetBlock: block
        )
        let safeBlock = context.targetBlock ?? block
        let prompt = """
        用户在终端执行了命令：\(safeBlock.command)
        退出码：\(safeBlock.exitCode.map(String.init) ?? "未知")
        输出摘要：
        \(String(safeBlock.output.prefix(1_200)))
        """
        requestAutomaticSessionTitle(prompt, reason: "terminal_command", redactionCount: context.redactionCount)
    }

    private static func normalizedAutomaticSessionTitle(_ raw: String) -> String? {
        var title = raw
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = title.replacingOccurrences(of: #"^(会话标题|标题|title)\s*[:：]\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'“”‘’`#*-•"))
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "。.!！?？:："))
        guard !title.isEmpty else { return nil }
        return String(title.prefix(24))
    }

    /// Executes a suggested command in the live zsh PTY and keeps its result in the AI conversation.
    func runSuggestedCommand(for aiBlock: AIAssistantBlock, command: String) {
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCmd.isEmpty else { return }

        aiBlock.pendingCommand = cleanCmd
        let baselineBlockCount = blockStore.blocks.count
        executeShellCommand(cleanCmd)

        Task { [weak self] in
            guard let self else { return }

            var capturedBlock: CommandBlock?
            for _ in 0..<250 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                guard self.blockStore.blocks.count > baselineBlockCount,
                      let latest = self.blockStore.blocks.last else { continue }

                aiBlock.linkedCommandBlockIDs.insert(latest.id)
                if !latest.isRunning {
                    capturedBlock = latest
                    break
                }
            }

            let rawOutput = capturedBlock?.output ?? self.emulator.recentPlainText(maxLines: 40)
            let redacted = SecretRedactor().redact(String(rawOutput.suffix(4_000)))
            aiBlock.redactionCount += redacted.redactionCount
            let observation = OpenAICompatibleProvider.AgentObservation(
                command: cleanCmd,
                exitCode: capturedBlock?.exitCode,
                output: redacted.text
            )
            let observationMsg = "命令已执行：\(cleanCmd)（退出码：\(capturedBlock?.exitCode.map(String.init) ?? "未知")）。输出：\n\(redacted.text)"
            aiBlock.appendObservation(
                observation,
                turnText: observationMsg
            )
            aiBlock.pendingCommand = nil
            aiBlock.updatedAt = Date()
        }
    }

    func runAgentStep(
        for aiBlock: AIAssistantBlock,
        command: String,
        authorizeRemainingCommands: Bool = false
    ) {
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCmd.isEmpty else { return }
        RuntimeLog.info("agent.step.started", fields: ["observation_count": String(aiBlock.observations.count)])
        guard let provider = settings.makeProvider() else {
            aiBlock.errorMessage = "无效的 LLM Base URL，请点击「AI 设置」检查。"
            RuntimeLog.warning("agent.step.invalid_endpoint")
            return
        }

        if authorizeRemainingCommands && !aiBlock.allowsAutomaticCommands {
            aiBlock.allowsAutomaticCommands = true
            RuntimeLog.info("agent.autonomy.granted", fields: ["scope": "conversation"])
        }

        aiTask?.cancel()
        cancelActiveAgentBridge()
        aiBlock.isLoading = true
        aiBlock.errorMessage = nil
        aiBlock.responseText = "正在执行 `$ \(cleanCmd)` …"
        aiBlock.pendingCommand = cleanCmd

        let baselineBlockCount = blockStore.blocks.count
        executeShellCommand(cleanCmd)

        aiTask = Task { [weak self] in
            guard let self else { return }

            // Wait for the executed CommandBlock to finish (up to 25 seconds)
            var capturedBlock: CommandBlock?
            for _ in 0..<250 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled {
                    aiBlock.pendingCommand = nil
                    return
                }
                if self.blockStore.blocks.count > baselineBlockCount,
                   let latest = self.blockStore.blocks.last {
                    aiBlock.linkedCommandBlockIDs.insert(latest.id)
                    if !latest.isRunning {
                        capturedBlock = latest
                        break
                    }
                }
            }

            let redactor = SecretRedactor()
            let rawOut = capturedBlock?.output ?? self.emulator.recentPlainText(maxLines: 60)
            let boundedOut = String(rawOut.suffix(4_000))
            let redacted = redactor.redact(boundedOut)
            aiBlock.redactionCount += redacted.redactionCount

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
            aiBlock.appendObservation(
                OpenAICompatibleProvider.AgentObservation(
                    command: cleanCmd,
                    exitCode: capturedBlock?.exitCode,
                    output: redacted.text
                ),
                turnText: observationMsg
            )
            aiBlock.pendingCommand = nil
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
                "safe_readonly_autorun": String(settings.autoRunSafeReadOnlyInAgent),
                "conversation_autonomy": String(aiBlock.allowsAutomaticCommands)
            ])
            let sdkOutput: String
            var usedCompatibilityMode = false
            do {
                sdkOutput = try await bridge.run(
                    config: provider.config,
                    turns: promptTurns,
                    terminalContext: contextText,
                    allowsAutomaticCommands: aiBlock.allowsAutomaticCommands,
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
                let commandSummary = aiBlock.observations
                    .map { "$ \($0.command) [exit=\($0.exitCode.map(String.init) ?? "未知")]" }
                    .joined(separator: "\n")
                requestAutomaticSessionTitle(
                    "用户目标：\(aiBlock.prompt)\nAI 总结：\(finalText)\n执行过的命令：\(commandSummary)",
                    reason: "ai_conversation",
                    redactionCount: aiBlock.redactionCount
                )
                aiBlock.isLoading = false
                RuntimeLog.info("agent.run.completed", fields: [
                    "model": provider.config.model,
                    "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000)),
                    "response_chars": String(finalText.count),
                    "tool_calls": String(aiBlock.observations.count),
                    "compatibility_mode": String(usedCompatibilityMode)
                ])

                let suggestedCommand = extractSuggestedCommand(from: finalText)
                let safeCommand = suggestedCommand.flatMap(SafeCommandClassifier.normalizedReadOnlyCommand)
                let automaticallyRunnableCommand: String?
                if settings.autoRunSafeReadOnlyInAgent, let safeCommand {
                    automaticallyRunnableCommand = safeCommand
                } else if aiBlock.allowsAutomaticCommands,
                          AgentOperationIntentClassifier.explicitlyRequestsAction(in: aiBlock.prompt),
                          usedCompatibilityMode,
                          let suggestedCommand,
                          !InteractiveCommandClassifier.isInteractiveOrRemote(suggestedCommand),
                          !SafeCommandClassifier.requiresManualReview(suggestedCommand) {
                    automaticallyRunnableCommand = suggestedCommand
                } else {
                    automaticallyRunnableCommand = nil
                }

                if aiBlock.observations.count < Self.maximumAutomaticAgentCommands,
                   let command = automaticallyRunnableCommand,
                   !aiBlock.observations.contains(where: { $0.command == command || $0.command == suggestedCommand }),
                   blockStore.activeBlock == nil {
                    runAgentStep(
                        for: aiBlock,
                        command: command,
                        authorizeRemainingCommands: aiBlock.allowsAutomaticCommands
                    )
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
        for try await chunk in provider.streamConversation(
            turns: turns,
            context: context,
            isRemoteScreen: false,
            allowsAutomaticCommands: aiBlock.allowsAutomaticCommands
        ) {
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
        guard !SafeCommandClassifier.requiresManualReview(command) else {
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": "high_impact_command"])
            return AgentSDKToolResult(
                executed: false,
                output: "Termora paused this high-impact command for review. Do not retry or replace it with an equivalent command; explain the proposed change and show the exact command so the user can choose whether to run it.",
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

        let safeCommand = SafeCommandClassifier.normalizedReadOnlyCommand(command)
        let allowedByReadOnlyPolicy = settings.autoRunSafeReadOnlyInAgent && safeCommand != nil
        let allowedByConversation = aiBlock.allowsAutomaticCommands
            && AgentOperationIntentClassifier.explicitlyRequestsAction(in: aiBlock.prompt)
        let commandToRun = safeCommand ?? command
        let alreadyExecuted = aiBlock.observations.contains {
            $0.command == command || $0.command == commandToRun
        }
        guard aiBlock.observations.count < Self.maximumAutomaticAgentCommands,
              allowedByReadOnlyPolicy || allowedByConversation,
              !alreadyExecuted else {
            let reason = aiBlock.observations.count >= Self.maximumAutomaticAgentCommands
                ? "automatic_step_limit"
                : alreadyExecuted ? "duplicate_command" : "approval_required"
            RuntimeLog.warning("agent.tool.denied", fields: ["reason": reason])
            return AgentSDKToolResult(
                executed: false,
                output: aiBlock.observations.count >= Self.maximumAutomaticAgentCommands
                    ? "Termora reached the 12-command limit for this AI conversation. Do not retry; summarize the result and ask the user to start a new AI conversation if more steps are needed."
                    : alreadyExecuted
                        ? "Termora already executed this command in the current AI conversation. Do not repeat it; use the recorded output."
                        : "Termora did not execute this command. It needs approval. Present it in one fenced sh code block so the user can choose to run it once. Do not retry it.",
                requiresApproval: true
            )
        }

        let baselineBlockCount = blockStore.blocks.count
        RuntimeLog.info("agent.tool.approved", fields: [
            "observation_count": String(aiBlock.observations.count),
            "authorization": allowedByReadOnlyPolicy && !allowedByConversation ? "read_only" : "conversation"
        ])
        aiBlock.pendingCommand = commandToRun
        executeShellCommand(commandToRun)
        let connectionProbeTimeout = SafeCommandClassifier.normalizedReadOnlyCommand(command)
            .map { $0.hasPrefix("/command -q ") } ?? false
        let waitLimit = connectionProbeTimeout ? 120 : 250
        for _ in 0..<waitLimit {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled {
                aiBlock.pendingCommand = nil
                RuntimeLog.warning("agent.tool.cancelled")
                return AgentSDKToolResult(
                    executed: false,
                    output: "Agent run was cancelled while waiting for terminal output.",
                    requiresApproval: false
                )
            }
            if blockStore.blocks.count > baselineBlockCount,
               let latest = blockStore.blocks.last {
                aiBlock.linkedCommandBlockIDs.insert(latest.id)
                if !latest.isRunning {
                    return recordAgentToolObservation(commandToRun, block: latest, fallbackOutput: nil, aiBlock: aiBlock)
                }
            }
        }
        if waitLimit == 120 {
            sendInterrupt()
        }
        return recordAgentToolObservation(
            commandToRun,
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
        let observationMessage = "命令已执行：\(command)（退出码：\(exitCode.map(String.init) ?? "未知")）。输出：\n\(redacted.text)"
        aiBlock.appendObservation(
            OpenAICompatibleProvider.AgentObservation(command: command, exitCode: exitCode, output: redacted.text),
            turnText: observationMessage,
            beforePendingAssistant: true
        )
        aiBlock.pendingCommand = nil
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

    /// Streams a multi-turn remote conversation and runs useful commands through the active terminal.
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

        let redactedScreen = SecretRedactor().redact(emulator.recentPlainText(maxLines: 90))
        lastRedactionCount = redactedScreen.redactionCount
        let attachedScreen = redactedScreen.text != rawLastSnapshottedScreen ? redactedScreen.text : nil
        if attachedScreen != nil { rawLastSnapshottedScreen = redactedScreen.text }

        let runStartedAt = Date()
        RuntimeLog.info("ai.remote.run.started", fields: [
            "model": provider.config.model,
            "turn_count": String(rawConversation.count),
            "screen_attached": String(attachedScreen != nil),
            "automatic_operation": String(settings.autoOperateInAgent),
            "redacted_count": String(redactedScreen.redactionCount)
        ])

        rawConversation.append(.init(role: "user", text: prompt, screenContext: attachedScreen))
        let assistantID = UUID()
        rawConversation.append(.init(id: assistantID, role: "assistant", text: ""))
        rawGeneratedCommand = ""

        let context = contextBuilder.build(
            currentDirectory: activeBastionProfile?.host ?? blockStore.currentDirectory,
            gitStatus: activeBastionProfile == nil ? gitStatus : nil,
            blocks: []
        )

        aiTask = Task { [weak self] in
            guard let self else { return }
            var currentAssistantID = assistantID
            var executedCommands = Set<String>()
            var executedStepCount = 0
            do {
                while !Task.isCancelled {
                    guard let assistantIndex = self.rawConversation.firstIndex(where: { $0.id == currentAssistantID }) else { break }
                    let historyForAPI = Array(self.rawConversation[..<assistantIndex])
                    var accumulated = ""
                    var thinkingBuffer = ""
                    for try await chunk in provider.streamConversation(
                        turns: historyForAPI,
                        context: context,
                        isRemoteScreen: true,
                        allowsAutomaticCommands: self.settings.autoOperateInAgent
                    ) {
                        try Task.checkCancellation()
                        switch chunk {
                        case .thinking(let text):
                            thinkingBuffer += text
                            if accumulated.isEmpty {
                                self.updateRawAssistantTurn(
                                    id: currentAssistantID,
                                    text: "思考中…（\(thinkingBuffer.count) 字）"
                                )
                            }
                        case .delta(let text):
                            accumulated += text
                            self.updateRawAssistantTurn(id: currentAssistantID, text: Self.stripThinkOnly(accumulated))
                        case .completed:
                            break
                        }
                    }

                    let finalText = Self.stripThinkOnly(accumulated).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !finalText.isEmpty else {
                        self.rawAIError = LLMProviderError.emptyResponse.localizedDescription
                        break
                    }
                    self.updateRawAssistantTurn(id: currentAssistantID, text: finalText)
                    self.rawGeneratedCommand = finalText

                    guard let suggestedCommand = self.extractSuggestedCommand(from: finalText) else { break }
                    let safeCommand = SafeCommandClassifier.normalizedReadOnlyCommand(suggestedCommand)
                    let canRunReadOnly = self.settings.autoRunSafeReadOnlyInAgent && safeCommand != nil
                    let canRunRequestedAction = self.settings.autoOperateInAgent
                        && AgentOperationIntentClassifier.explicitlyRequestsAction(in: prompt)
                    guard canRunReadOnly || canRunRequestedAction else {
                        self.rawAIError = "这轮是提问或只读排查，Agent 只会自动运行安全只读命令。要执行其他操作，请明确提出操作目标。"
                        break
                    }
                    let command = safeCommand ?? suggestedCommand
                    guard executedStepCount < Self.maximumAutomaticAgentCommands else {
                        self.rawAIError = "Agent 已达到本轮 12 步上限。检查当前结果后可继续追问。"
                        break
                    }
                    guard !executedCommands.contains(command) else {
                        self.rawAIError = "Agent 检测到重复命令，已停止以避免重复执行。"
                        break
                    }
                    guard !SafeCommandClassifier.requiresManualReview(command) else {
                        self.rawAIError = "自动操作已暂停：这条命令涉及高影响改动，请检查建议命令后再执行。"
                        break
                    }
                    guard !InteractiveCommandClassifier.isInteractiveOrRemote(command) else {
                        self.rawAIError = "自动操作已暂停：交互式程序或新的 SSH/远程连接需要你手动启动。"
                        break
                    }
                    guard self.isRunning else {
                        self.rawAIError = "当前终端已断开，Agent 无法执行命令。"
                        break
                    }

                    let result = await self.executeRawAgentCommand(command)
                    try Task.checkCancellation()
                    executedCommands.insert(command)
                    executedStepCount += 1
                    self.rawConversation.append(.init(
                        role: "tool",
                        text: Self.rawAgentObservationText(result),
                        linkedCommandBlockID: result.linkedCommandBlockID
                    ))
                    guard result.completed else {
                        self.rawAIError = "命令已发送，但终端没有返回稳定结果；Agent 已暂停，避免误重复执行。"
                        break
                    }
                    let nextAssistantID = UUID()
                    self.rawConversation.append(.init(id: nextAssistantID, role: "assistant", text: ""))
                    currentAssistantID = nextAssistantID
                }

                let finalText = self.rawConversation.last(where: { $0.role == "assistant" })?.text ?? ""
                if !finalText.isEmpty {
                    RuntimeLog.info("ai.remote.run.completed", fields: [
                        "model": provider.config.model,
                        "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000)),
                        "response_chars": String(finalText.count),
                        "executed_steps": String(executedStepCount)
                    ])
                } else {
                    self.rawConversation.removeAll { $0.id == assistantID && $0.text.isEmpty }
                    self.rawGeneratedCommand = ""
                    RuntimeLog.error("ai.remote.run.empty_response", fields: [
                        "model": provider.config.model,
                        "duration_ms": String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                    ])
                }
            } catch is CancellationError {
                self.rawConversation.removeAll { $0.role == "assistant" && $0.text.isEmpty }
                RuntimeLog.warning("ai.remote.run.cancelled", fields: ["model": provider.config.model])
            } catch {
                self.rawConversation.removeAll { $0.role == "assistant" && $0.text.isEmpty }
                self.rawAIError = error.localizedDescription
                var fields = RuntimeLog.errorDetails(error)
                fields["model"] = provider.config.model
                fields["duration_ms"] = String(Int(Date().timeIntervalSince(runStartedAt) * 1_000))
                RuntimeLog.error("ai.remote.run.failed", fields: fields)
            }
            self.isGeneratingRawAI = false
        }
    }

    private func updateRawAssistantTurn(id: UUID, text: String) {
        rawGeneratedCommand = text
        guard let index = rawConversation.firstIndex(where: { $0.id == id }) else { return }
        rawConversation[index].text = text
    }

    private func executeRawAgentCommand(
        _ command: String
    ) async -> RawAgentCommandExecutionSnapshot {
        let beforeText = emulator.recentPlainText(maxLines: 100)
        let previousRevision = renderRevision
        let previousBlockIDs = Set(blockStore.blocks.map(\.id))
        executeShellCommand(command, capturesRawResponse: false)

        var lastRevision = previousRevision
        var lastOutputAt: Date?
        let startedAt = Date()
        for _ in 0..<450 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled {
                return RawAgentCommandExecutionSnapshot(
                    observation: .init(command: command, exitCode: nil, output: "Agent 操作已取消。"),
                    completed: false,
                    linkedCommandBlockID: nil
                )
            }

            let trackedBlock = blockStore.blocks.last(where: { block in
                !previousBlockIDs.contains(block.id) &&
                    block.command.trimmingCharacters(in: .whitespacesAndNewlines) == command
            })
            if let block = trackedBlock, !block.isRunning {
                let redacted = SecretRedactor().redact(String(block.output.suffix(4_000)))
                return RawAgentCommandExecutionSnapshot(
                    observation: .init(command: command, exitCode: block.exitCode, output: redacted.text),
                    completed: true,
                    linkedCommandBlockID: block.id
                )
            }

            if renderRevision != lastRevision {
                lastRevision = renderRevision
                lastOutputAt = Date()
            }
            if trackedBlock == nil,
               let lastOutputAt,
               Date().timeIntervalSince(lastOutputAt) >= 1.25,
               Date().timeIntervalSince(startedAt) >= 1.5 {
                let afterText = emulator.recentPlainText(maxLines: 100)
                let delta = Self.terminalTextDelta(from: beforeText, to: afterText)
                let redacted = SecretRedactor().redact(String(delta.suffix(4_000)))
                return RawAgentCommandExecutionSnapshot(
                    observation: .init(command: command, exitCode: nil, output: redacted.text),
                    completed: true,
                    linkedCommandBlockID: nil
                )
            }
        }

        let afterText = emulator.recentPlainText(maxLines: 100)
        let redacted = SecretRedactor().redact(String(Self.terminalTextDelta(from: beforeText, to: afterText).suffix(4_000)))
        return RawAgentCommandExecutionSnapshot(
            observation: .init(
                command: command,
                exitCode: nil,
                output: redacted.text.isEmpty ? "命令已发送，但 45 秒内没有观察到命令完成。" : redacted.text
            ),
            completed: false,
            linkedCommandBlockID: blockStore.blocks.last(where: { !previousBlockIDs.contains($0.id) })?.id
        )
    }

    private static func terminalTextDelta(from before: String, to after: String) -> String {
        let commonPrefixCount = zip(before, after).prefix { $0.0 == $0.1 }.count
        let delta = String(after.dropFirst(commonPrefixCount))
        return delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? after : delta
    }

    private static func rawAgentObservationText(
        _ result: RawAgentCommandExecutionSnapshot
    ) -> String {
        let exitCode = result.observation.exitCode.map(String.init) ?? "未知"
        let output = result.observation.output.isEmpty ? "（终端未返回文本输出）" : result.observation.output
        return "命令：\(result.observation.command)\n结果状态：\(result.completed ? "已返回" : "未能确认完成")\n退出码：\(exitCode)\n终端输出：\n\(output)\n请依据输出继续完成用户目标，不要重复执行这条命令。"
    }

    func clearRawConversation() {
        aiTask?.cancel()
        cancelActiveAgentBridge()
        isGeneratingRawAI = false
        archiveRawConversation()
        rawConversation.removeAll()
        rawGeneratedCommand = ""
        rawLastSnapshottedScreen = ""
        rawAIError = nil
    }

    func archiveRawConversation() {
        guard rawConversation.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return
        }
        let turns = rawConversation.suffix(80).map { turn in
            OpenAICompatibleProvider.AIConversationTurn(
                id: turn.id,
                role: turn.role,
                text: turn.text,
                screenContext: nil,
                createdAt: turn.createdAt,
                linkedCommandBlockID: turn.linkedCommandBlockID
            )
        }
        let title = turns.first(where: { $0.role == "user" })?.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(32).description ?? ""
        archivedRawConversations.insert(
            ArchivedAIConversation(
                title: title.isEmpty ? "已归档 AI 会话" : title,
                startedAt: turns.first?.createdAt ?? Date(),
                endedAt: turns.last?.createdAt ?? Date(),
                turns: turns
            ),
            at: 0
        )
        if archivedRawConversations.count > 12 {
            archivedRawConversations.removeLast(archivedRawConversations.count - 12)
        }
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
        if !execute {
            isRawCommandOverlayOpen = false
        }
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
