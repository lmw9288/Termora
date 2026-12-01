import AppKit
import NeuralTermCore
import Observation
import SwiftUI

struct CommandSnippet: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var command: String
    var category: String
    var isBuiltIn: Bool = false
    var createdAt: Date = Date()
}

@MainActor
@Observable
final class SnippetStore {
    private static let storageKey = "NeuralTerm.Snippets.v1"

    var snippets: [CommandSnippet] = [] {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([CommandSnippet].self, from: data),
           !decoded.isEmpty {
            self.snippets = decoded
        } else {
            self.snippets = Self.builtInDefaults
            save()
        }
    }

    func addSnippet(title: String, command: String, category: String = "自定义") {
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? String(trimmedCmd.prefix(48)) : cleanTitle
        let cleanCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = CommandSnippet(
            title: finalTitle,
            command: trimmedCmd,
            category: cleanCategory.isEmpty ? "自定义" : cleanCategory,
            isBuiltIn: false
        )
        snippets.insert(snippet, at: 0)
    }

    @discardableResult
    func saveFromCommand(_ command: String, title: String? = nil) -> CommandSnippet? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = snippets.first(where: { $0.command == trimmed }) {
            return existing
        }
        let snippet = CommandSnippet(
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? String(trimmed.prefix(48)),
            command: trimmed,
            category: "收藏命令",
            isBuiltIn: false
        )
        snippets.insert(snippet, at: 0)
        return snippet
    }

    func contains(command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return snippets.contains { $0.command == trimmed }
    }

    func deleteSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
    }

    func resetDefaults() {
        let custom = snippets.filter { !$0.isBuiltIn }
        snippets = custom + Self.builtInDefaults
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snippets) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private static let builtInDefaults: [CommandSnippet] = [
        CommandSnippet(
            title: "查看监听端口与进程",
            command: "ss -tulpn 2>/dev/null || lsof -iTCP -sTCP:LISTEN -nP",
            category: "网络排查",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "磁盘空间与目录占用 Top 15",
            command: "df -h && du -sh * 2>/dev/null | sort -hr | head -n 15",
            category: "系统运维",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "高 CPU 占用进程 Top 15",
            command: "ps aux | sort -rk 3 | head -n 16",
            category: "系统运维",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "最近系统错误日志 (journalctl/syslog)",
            command: "journalctl -p err -n 50 --no-pager 2>/dev/null || tail -n 80 /var/log/syslog",
            category: "日志排查",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "Docker 运行容器与端口概览",
            command: "docker ps --format \"table {{.Names}}\\t{{.Status}}\\t{{.Ports}}\"",
            category: "Docker / K8s",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "Kubernetes 非正常状态 Pod",
            command: "kubectl get pods -A | grep -Ev 'Running|Completed'",
            category: "Docker / K8s",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "查找近 24 小时内新增大文件 (>10MB)",
            command: "find . -type f -mtime -1 -size +10M -exec ls -lh {} +",
            category: "系统运维",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "Git 精简提交分支图 (近 20 条)",
            command: "git log --oneline --graph --decorate -n 20",
            category: "Git",
            isBuiltIn: true
        ),
        CommandSnippet(
            title: "检查 TLS/HTTPS 证书有效期",
            command: "echo | openssl s_client -servername example.com -connect example.com:443 2>/dev/null | openssl x509 -noout -dates",
            category: "网络排查",
            isBuiltIn: true
        )
    ]
}

private enum PaletteItemKind: Identifiable {
    case snippet(CommandSnippet)
    case history(PaletteHistoryEntry)
    case session(id: UUID, title: String, subtitle: String, searchText: String)
    case action(id: String, title: String, subtitle: String, icon: String, shortcut: String?, run: () -> Void)
    case bastion(BastionProfile)
    case theme(TerminalTheme)
    case workspace(WorkspaceLaunchPreset)

    var id: String {
        switch self {
        case .snippet(let s): return "snippet-\(s.id.uuidString)"
        case .history(let entry): return entry.id
        case .session(let id, _, _, _): return "session-\(id.uuidString)"
        case .action(let id, _, _, _, _, _): return "action-\(id)"
        case .bastion(let b): return "bastion-\(b.id.uuidString)"
        case .theme(let t): return "theme-\(t.id)"
        case .workspace(let preset): return "workspace-\(preset.id.uuidString)"
        }
    }

    var searchBlob: String {
        switch self {
        case .snippet(let s):
            return "\(s.title) \(s.command) \(s.category)"
        case .history(let entry):
            return "\(entry.command) \(entry.context) 历史 history"
        case .session(_, let title, let subtitle, let searchText):
            return "\(title) \(subtitle) \(searchText) 终端 会话 session"
        case .action(_, let title, let subtitle, _, _, _):
            return "\(title) \(subtitle)"
        case .bastion(let b):
            return "\(b.name) \(b.username) \(b.host) bastion ssh jumpserver"
        case .theme(let t):
            return "\(t.name) \(t.id) theme 主题 配色 \(t.isDark ? "深色" : "浅色")"
        case .workspace(let preset):
            return "\(preset.name) 工作区 workspace 布局 分屏 预设 preset"
        }
    }
}

private struct PaletteHistoryEntry: Identifiable {
    let id: String
    let sessionID: UUID
    let command: String
    let context: String
}

struct CommandPaletteSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var workspace: WorkspaceStore
    @Binding var showSettingsSheet: Bool
    @Binding var showBastionSheet: Bool
    @Binding var showWorkspacePresetsSheet: Bool

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var showNewSnippetForm = false
    @State private var newTitle = ""
    @State private var newCommand = ""
    @State private var newCategory = "自定义"
    @State private var toastMessage: String?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedArgumentName: String?
    @State private var activeSnippet: CommandSnippet?
    @State private var snippetArgumentValues: [String: String] = [:]

    private var allItems: [PaletteItemKind] {
        var list: [PaletteItemKind] = []

        // Recent shell commands and open terminals share the same searchable palette.
        list.append(contentsOf: commandHistoryItems.map(PaletteItemKind.history))
        for tab in workspace.tabs {
            for (paneIndex, session) in tab.root.allSessions.enumerated() {
                let location = abbreviatedPath(session.blockStore.currentDirectory)
                let connection: String
                if let profile = session.activeBastionProfile {
                    connection = "SSH · \(profile.name.isEmpty ? profile.host : profile.name)"
                } else {
                    connection = "本机终端"
                }
                let title = tab.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    ?? (tab.root.allSessions.count > 1
                        ? "\(tab.displayTitle) · 窗格 \(paneIndex + 1)"
                        : tab.displayTitle)
                let subtitle = "\(connection) · \(location)"
                let searchText = [
                    session.title,
                    session.activeBastionProfile?.username,
                    session.activeBastionProfile?.host,
                    session.activeBastionProfile?.jumpServerTarget,
                    tab.customTitle
                ].compactMap { $0 }.joined(separator: " ")
                list.append(.session(
                    id: session.id,
                    title: title,
                    subtitle: subtitle,
                    searchText: searchText
                ))
            }
        }

        // Saved snippets follow recent history so the most-used commands are closest at hand.
        for s in workspace.snippetStore.snippets {
            list.append(.snippet(s))
        }

        // 2. Workspace & session actions
        list.append(.action(
            id: "export-md",
            title: "导出当前会话为 Markdown",
            subtitle: "复制命令行块、输出与 AI 诊断到剪贴板",
            icon: "doc.richtext",
            shortcut: nil
        ) {
            let md = workspace.activeSession.exportSessionAsMarkdown()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(md, forType: .string)
            dismiss()
        })

        list.append(.action(
            id: "ai-helper",
            title: "唤起 AI 命令助手 / Agent",
            subtitle: "根据当前目录或远程屏幕上下文生成命令",
            icon: "sparkles",
            shortcut: "⌘K"
        ) {
            dismiss()
            workspace.activeSession.activateAIHelper()
        })

        list.append(.action(
            id: "toggle-mode",
            title: "切换 Block 流 / 纯直通模式",
            subtitle: "当前: \(workspace.activeSession.shouldShowRawTerminal ? "纯直通终端" : "Block 智能流")",
            icon: "rectangle.stack",
            shortcut: "⌘\\"
        ) {
            workspace.activeSession.toggleDisplayMode()
            dismiss()
        })

        list.append(.action(
            id: "bastion-mgr",
            title: "打开堡垒机 / JumpServer 管理",
            subtitle: "配置连接、自动 TOTP 密钥、~/.ssh/config 导入",
            icon: "shield.lefthalf.filled",
            shortcut: "⌘G"
        ) {
            dismiss()
            showBastionSheet = true
        })

        list.append(.action(
            id: "split-h",
            title: "左右分屏",
            subtitle: "在右侧新建并排终端窗格",
            icon: "rectangle.split.2x1",
            shortcut: "⌘D"
        ) {
            workspace.splitActivePane(axis: .horizontal)
            dismiss()
        })

        list.append(.action(
            id: "split-v",
            title: "上下分屏",
            subtitle: "在下方新建垂直终端窗格",
            icon: "rectangle.split.1x2",
            shortcut: "⌘⇧D"
        ) {
            workspace.splitActivePane(axis: .vertical)
            dismiss()
        })

        if workspace.activeTab.root.allSessions.count > 1 {
            list.append(.action(
                id: "zoom-pane",
                title: workspace.activeTab.isPaneZoomed ? "还原分屏窗格布局" : "最大化当前分屏窗格",
                subtitle: "临时放大当前焦点的分屏终端",
                icon: workspace.activeTab.isPaneZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                shortcut: "⌘⇧M"
            ) {
                workspace.toggleActivePaneZoom()
                dismiss()
            })

            list.append(.action(
                id: "broadcast-input",
                title: workspace.activeTab.isBroadcastInput ? "关闭同页广播输入" : "开启同页广播输入",
                subtitle: "同步发送按键与命令到当前标签所有分屏窗格",
                icon: "dot.radiowaves.left.and.right",
                shortcut: "⌘⇧B"
            ) {
                workspace.toggleBroadcastInput()
                dismiss()
            })
        }

        list.append(.action(
            id: "new-tab",
            title: "新建终端标签页",
            subtitle: "继承当前工作目录",
            icon: "plus.square",
            shortcut: "⌘T"
        ) {
            workspace.newTab()
            dismiss()
        })

        list.append(.action(
            id: "search",
            title: "终端内查找",
            subtitle: "高亮搜索命令块或回滚缓冲区文本",
            icon: "magnifyingglass",
            shortcut: "⌘F"
        ) {
            dismiss()
            workspace.activeSession.isSearchBarOpen = true
        })

        list.append(.action(
            id: "clear",
            title: "清屏 / 清空当前记录",
            subtitle: "清理命令流或发送清屏控制序列",
            icon: "trash",
            shortcut: "⌘L"
        ) {
            workspace.activeSession.clearTerminal()
            dismiss()
        })

        list.append(.action(
            id: "settings",
            title: "AI 模型与主题外观设置",
            subtitle: "Endpoint、API Key、配色主题与窗口透明度",
            icon: "slider.horizontal.3",
            shortcut: "⌘,"
        ) {
            dismiss()
            showSettingsSheet = true
        })

        list.append(.action(
            id: "workspace-presets",
            title: "保存 / 管理工作区预设",
            subtitle: "复用当前标签的分屏、目录与 SSH 配置",
            icon: "square.stack.3d.up",
            shortcut: nil
        ) {
            dismiss()
            showWorkspacePresetsSheet = true
        })

        // 3. Quick Bastion connect entries
        for profile in workspace.bastionStore.profiles {
            list.append(.bastion(profile))
        }

        for preset in workspace.launchPresets {
            list.append(.workspace(preset))
        }

        // 4. Quick theme switchers
        for theme in TerminalTheme.darkThemes + TerminalTheme.lightThemes {
            list.append(.theme(theme))
        }

        return list
    }

    private var filteredItems: [PaletteItemKind] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allItems }
        return allItems.enumerated().compactMap { index, item -> (item: PaletteItemKind, score: Int, index: Int)? in
            guard let score = Self.matchScore(trimmed, in: item.searchBlob) else { return nil }
            return (item, score, index)
        }
        .sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
        .map(\.item)
    }

    private var commandHistoryItems: [PaletteHistoryEntry] {
        let sessions = workspace.tabs.flatMap { tab in
            tab.root.allSessions.map { (tab: tab, session: $0) }
        }
        let recentBlocks = sessions.flatMap { item in
            item.session.blockStore.blocks.suffix(60).map { (item: item, block: $0) }
        }
        .sorted { $0.block.startedAt > $1.block.startedAt }

        var results: [PaletteHistoryEntry] = []
        var seenPerSession = Set<String>()
        var seenCommands = Set<String>()

        for (item, block) in recentBlocks {
            let command = block.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { continue }
            let key = "\(item.session.id.uuidString):\(command)"
            guard seenPerSession.insert(key).inserted else { continue }
            seenCommands.insert(command)
            let context = "\(sessionDescription(item.tab, item.session)) · \(abbreviatedPath(block.cwd)) · \(block.startedAt.formatted(date: .omitted, time: .shortened))"
            results.append(PaletteHistoryEntry(
                id: "history-\(block.id.uuidString)",
                sessionID: item.session.id,
                command: command,
                context: context
            ))
        }

        // The active shell's persisted history fills gaps left by sessions that have already closed.
        let activeSession = workspace.activeSession
        let activeTab = workspace.activeTab
        for (index, command) in activeSession.commandHistory.enumerated().reversed() {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenCommands.insert(trimmed).inserted else { continue }
            results.append(PaletteHistoryEntry(
                id: "history-\(activeSession.id.uuidString)-\(index)",
                sessionID: activeSession.id,
                command: trimmed,
                context: "\(sessionDescription(activeTab, activeSession)) · Shell 历史"
            ))
        }

        // Keep a useful recent view while still searching a broad but bounded history.
        let limit = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 8 : 240
        return Array(results.prefix(limit))
    }

    private func sessionDescription(_ tab: TerminalTab, _ session: TerminalSessionController) -> String {
        if let profile = session.activeBastionProfile {
            return "SSH · \(profile.name.isEmpty ? profile.host : profile.name)"
        }
        return tab.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "本机终端"
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func parameterNames(in command: String) -> [String] {
        let pattern = #"\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(command.startIndex..<command.endIndex, in: command)
        let source = command as NSString
        var names: [String] = []
        for match in regex.matches(in: command, range: range) where match.numberOfRanges > 1 {
            let name = source.substring(with: match.range(at: 1))
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private func resolvedCommand(for snippet: CommandSnippet, values: [String: String]) -> String {
        let pattern = #"\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return snippet.command }
        let matches = regex.matches(
            in: snippet.command,
            range: NSRange(snippet.command.startIndex..<snippet.command.endIndex, in: snippet.command)
        )
        let source = snippet.command as NSString
        let result = NSMutableString(string: snippet.command)
        for match in matches.reversed() where match.numberOfRanges > 1 {
            let name = source.substring(with: match.range(at: 1))
            let value = values[name] ?? ""
            result.replaceCharacters(in: match.range, with: shellQuote(value))
        }
        return result as String
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func beginSnippet(_ snippet: CommandSnippet, runImmediately: Bool) {
        let names = parameterNames(in: snippet.command)
        guard !names.isEmpty else {
            useSnippet(snippet, command: snippet.command, runImmediately: runImmediately)
            return
        }
        activeSnippet = snippet
        snippetArgumentValues = Dictionary(uniqueKeysWithValues: names.map { ($0, "") })
        searchFocused = false
        focusedArgumentName = names.first
    }

    private func useSnippet(_ snippet: CommandSnippet, command: String, runImmediately: Bool) {
        let session = workspace.activeSession
        if session.shouldShowRawTerminal {
            session.sendInput(runImmediately ? command + "\r" : command)
        } else if runImmediately {
            session.executeShellCommand(command)
        } else {
            session.inputText = command
        }
        activeSnippet = nil
        dismiss()
    }

    private func submitParameterizedSnippet(_ snippet: CommandSnippet, runImmediately: Bool) {
        let names = parameterNames(in: snippet.command)
        guard names.allSatisfy({ !(snippetArgumentValues[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            toastMessage = "请填写所有参数"
            return
        }
        useSnippet(
            snippet,
            command: resolvedCommand(for: snippet, values: snippetArgumentValues),
            runImmediately: runImmediately
        )
    }

    private static func matchScore(_ query: String, in candidate: String) -> Int? {
        let locale = Locale.current
        let normalizedCandidate = candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let terms = query
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return 0 }

        let characters = Array(normalizedCandidate)
        var total = 0
        for term in terms {
            if let range = normalizedCandidate.range(of: term) {
                let offset = normalizedCandidate.distance(from: normalizedCandidate.startIndex, to: range.lowerBound)
                total += 1_000 + term.count * 12 - min(offset * 3, 600)
                continue
            }

            var cursor = 0
            var termScore = 0
            for character in term {
                guard cursor < characters.count,
                      let match = characters[cursor...].firstIndex(of: character) else { return nil }
                let gap = match - cursor
                termScore += gap == 0 ? 12 : max(1, 12 - gap)
                if match == 0 || (!characters[match - 1].isLetter && !characters[match - 1].isNumber) {
                    termScore += 5
                }
                cursor = match + 1
            }
            total += termScore
        }
        return total
    }

    var body: some View {
        VStack(spacing: 0) {
            if let activeSnippet {
                HStack(spacing: 10) {
                    Button {
                        self.activeSnippet = nil
                        searchFocused = true
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)

                    Divider().frame(height: 18)

                    Text("填写命令参数")
                        .font(.system(size: 13, weight: .semibold))
                    Text(activeSnippet.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    Text("ESC 返回")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider()
                snippetArgumentComposer(activeSnippet)
            } else {
                // Search header
                HStack(spacing: 10) {
                    Image(systemName: "command")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.blue)

                    TextField("搜索命令历史、已打开终端、片段、堡垒机或主题…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($searchFocused)
                        .onSubmit {
                            executeSelected(runImmediately: NSApp.currentEvent?.modifierFlags.contains(.command) ?? false)
                        }

                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showNewSnippetForm.toggle()
                        }
                    } label: {
                        Label(showNewSnippetForm ? "收起" : "新增片段", systemImage: showNewSnippetForm ? "chevron.up" : "plus")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.14), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)

                    Text("ESC")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if showNewSnippetForm {
                    Divider()
                    newSnippetComposer
                }

                Divider()

                // Result list
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if filteredItems.isEmpty {
                                Text("没有匹配的命令、终端或操作")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 28)
                            } else {
                                ForEach(Array(filteredItems.enumerated()), id: \.element.id) { idx, item in
                                    rowView(item, isSelected: idx == selectedIndex)
                                        .id(item.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            selectedIndex = idx
                                            activate(item, runImmediately: false)
                                        }
                                }
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        if filteredItems.indices.contains(newIdx) {
                            withAnimation(.easeOut(duration: 0.08)) {
                                proxy.scrollTo(filteredItems[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 12) {
                    Text("↑↓ 选择 · ⏎ 填入命令 / 切换终端 · ⌘⏎ 运行片段或历史命令")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let toastMessage {
                        Text(toastMessage)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    Text("共 \(filteredItems.count) 项")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 640, height: 470)
        .onAppear {
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            guard activeSnippet == nil else { return .ignored }
            guard !filteredItems.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex - 1 + filteredItems.count) % filteredItems.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard activeSnippet == nil else { return .ignored }
            guard !filteredItems.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex + 1) % filteredItems.count
            return .handled
        }
        .onKeyPress(.escape) {
            if activeSnippet != nil {
                activeSnippet = nil
                snippetArgumentValues = [:]
                searchFocused = true
            } else {
                dismiss()
            }
            return .handled
        }
    }

    private var newSnippetComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("片段标题（例：重启 Nginx）", text: $newTitle)
                    .textFieldStyle(.roundedBorder)
                TextField("分组（例：系统运维）", text: $newCategory)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
            }
            HStack(spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if newCommand.isEmpty {
                        Text("Shell 命令模板，支持多行。用 {{name}} 声明运行时参数")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    }
                    TextEditor(text: $newCommand)
                        .font(.system(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(4)
                }
                .frame(height: 76)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))

                Button("保存片段") {
                    workspace.snippetStore.addSnippet(title: newTitle, command: newCommand, category: newCategory)
                    newTitle = ""
                    newCommand = ""
                    showNewSnippetForm = false
                    toastMessage = "已保存片段"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(newCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("参数会在使用时逐项填写，并自动按单个 Shell 参数转义。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.03))
    }

    private func snippetArgumentComposer(_ snippet: CommandSnippet) -> some View {
        let names = parameterNames(in: snippet.command)
        let hasAllValues = names.allSatisfy {
            !(snippetArgumentValues[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        return VStack(alignment: .leading, spacing: 12) {
            Text(snippet.category)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(names, id: \.self) { name in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            TextField("输入 \(name)", text: Binding(
                                get: { snippetArgumentValues[name] ?? "" },
                                set: { snippetArgumentValues[name] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .focused($focusedArgumentName, equals: name)
                        }
                    }

                    Text(hasAllValues ? resolvedCommand(for: snippet, values: snippetArgumentValues) : snippet.command)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.vertical, 2)
            }

            Text("参数作为单个 Shell 值处理；模板里的参数位置请不要再加引号。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            HStack {
                Button("填入终端") {
                    submitParameterizedSnippet(snippet, runImmediately: false)
                }
                .buttonStyle(.bordered)
                .disabled(!hasAllValues)

                Spacer()

                Button("运行命令") {
                    submitParameterizedSnippet(snippet, runImmediately: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!hasAllValues)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            focusedArgumentName = names.first
        }
    }

    @ViewBuilder
    private func rowView(_ item: PaletteItemKind, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            switch item {
            case .history(let entry):
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.command)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    Text(entry.context)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("填入") {
                    activate(item, runImmediately: false)
                }
                .font(.system(size: 10.5))
                .buttonStyle(.plain)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.08), in: Capsule())

                Button("运行") {
                    activate(item, runImmediately: true)
                }
                .font(.system(size: 10.5, weight: .medium))
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.blue.opacity(0.16), in: Capsule())
                .foregroundStyle(.blue)

            case .session(_, let title, let subtitle, _):
                Image(systemName: "terminal")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.green)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text("切换")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)

            case .snippet(let snippet):
                Image(systemName: "text.badge.star")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(snippet.title)
                            .font(.system(size: 12.5, weight: .medium))
                        Text(snippet.category)
                            .font(.system(size: 10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Text(snippet.command)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    activate(item, runImmediately: false)
                } label: {
                    Text("填入")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    activate(item, runImmediately: true)
                } label: {
                    Label("执行", systemImage: "play.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.18), in: Capsule())
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)

                if !snippet.isBuiltIn {
                    Button {
                        workspace.snippetStore.deleteSnippet(snippet.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("删除此自定义片段")
                }

            case .action(_, let title, let subtitle, let icon, let shortcut, _):
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.blue)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }

            case .bastion(let profile):
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.green)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("连接堡垒机 · \(profile.name)")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("\(profile.username)@\(profile.host):\(profile.port)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("新建连接标签")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)

            case .theme(let theme):
                Circle()
                    .fill(Color(red: theme.accent.r, green: theme.accent.g, blue: theme.accent.b))
                    .overlay(
                        Circle().stroke(Color(red: theme.foreground.r, green: theme.foreground.g, blue: theme.foreground.b), lineWidth: 1)
                    )
                    .frame(width: 14, height: 14)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("切换主题 · \(theme.name)")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(theme.isDark ? "深色主题" : "浅色主题")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if workspace.aiSettings.selectedThemeID == theme.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.blue)
                }

            case .workspace(let preset):
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 12.5))
                    .foregroundStyle(workspace.canLaunch(preset) ? Color.accentColor : Color.orange)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("打开工作区 · \(preset.name)")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("\(preset.root.paneCount) 个窗格 · \(preset.root.bastionProfileIDs.count) 个 SSH")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !workspace.canLaunch(preset) {
                    Text("缺少连接配置")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                } else {
                    Text("新建标签")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.blue.opacity(0.14) : Color.clear)
        )
    }

    private func executeSelected(runImmediately: Bool) {
        guard filteredItems.indices.contains(selectedIndex) else { return }
        activate(filteredItems[selectedIndex], runImmediately: runImmediately)
    }

    private func activate(_ item: PaletteItemKind, runImmediately: Bool) {
        switch item {
        case .history(let entry):
            guard let (tab, session) = workspace.tabs.compactMap({ tab in
                tab.root.session(withID: entry.sessionID).map { (tab, $0) }
            }).first else {
                toastMessage = "该历史命令所属的终端已关闭"
                return
            }
            workspace.selectedTabID = tab.id
            tab.focusedPaneID = session.id
            if session.shouldShowRawTerminal {
                session.sendInput(runImmediately ? entry.command + "\r" : entry.command)
            } else if runImmediately {
                session.executeShellCommand(entry.command)
            } else {
                session.inputText = entry.command
            }
            dismiss()

        case .session(let sessionID, _, _, _):
            guard let (tab, _) = workspace.tabs.compactMap({ tab in
                tab.root.session(withID: sessionID).map { (tab, $0) }
            }).first else {
                toastMessage = "该终端已经关闭"
                return
            }
            workspace.selectedTabID = tab.id
            tab.focusedPaneID = sessionID
            dismiss()

        case .snippet(let snippet):
            beginSnippet(snippet, runImmediately: runImmediately)

        case .action(_, _, _, _, _, let run):
            run()

        case .bastion(let profile):
            workspace.connectBastion(profile)
            dismiss()

        case .theme(let theme):
            workspace.aiSettings.selectedThemeID = theme.id
            dismiss()

        case .workspace(let preset):
            guard workspace.launch(preset) else {
                toastMessage = "此预设引用的堡垒机配置已删除，请重新保存。"
                return
            }
            dismiss()
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
