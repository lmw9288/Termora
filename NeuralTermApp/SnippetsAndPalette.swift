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
    case action(id: String, title: String, subtitle: String, icon: String, shortcut: String?, run: () -> Void)
    case bastion(BastionProfile)
    case theme(TerminalTheme)

    var id: String {
        switch self {
        case .snippet(let s): return "snippet-\(s.id.uuidString)"
        case .action(let id, _, _, _, _, _): return "action-\(id)"
        case .bastion(let b): return "bastion-\(b.id.uuidString)"
        case .theme(let t): return "theme-\(t.id)"
        }
    }

    var searchBlob: String {
        switch self {
        case .snippet(let s):
            return "\(s.title) \(s.command) \(s.category)"
        case .action(_, let title, let subtitle, _, _, _):
            return "\(title) \(subtitle)"
        case .bastion(let b):
            return "\(b.name) \(b.username) \(b.host) bastion ssh jumpserver"
        case .theme(let t):
            return "\(t.name) \(t.id) theme 主题 配色"
        }
    }
}

struct CommandPaletteSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Bindable var workspace: WorkspaceStore
    @Binding var showSettingsSheet: Bool
    @Binding var showBastionSheet: Bool

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var showNewSnippetForm = false
    @State private var newTitle = ""
    @State private var newCommand = ""
    @State private var newCategory = "自定义"
    @State private var toastMessage: String?
    @FocusState private var searchFocused: Bool

    private var allItems: [PaletteItemKind] {
        var list: [PaletteItemKind] = []

        // 1. Snippets first so typing shell commands matches instantly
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

        // 3. Quick Bastion connect entries
        for profile in workspace.bastionStore.profiles {
            list.append(.bastion(profile))
        }

        // 4. Quick theme switchers
        for theme in TerminalTheme.builtInThemes {
            list.append(.theme(theme))
        }

        return list
    }

    private var filteredItems: [PaletteItemKind] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allItems }
        return allItems.filter { $0.searchBlob.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search header
            HStack(spacing: 10) {
                Image(systemName: "command")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)

                TextField("搜索命令片段、堡垒机、配色主题或工作区操作…", text: $query)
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
                            Text("没有匹配的命令片段或操作")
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
                Text("↑↓ 选择 · ⏎ 填入命令 / 执行操作 · ⌘⏎ 直接运行片段")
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
        .frame(width: 640, height: 470)
        .onAppear {
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            guard !filteredItems.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex - 1 + filteredItems.count) % filteredItems.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !filteredItems.isEmpty else { return .ignored }
            selectedIndex = (selectedIndex + 1) % filteredItems.count
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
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
                TextField("Shell 命令内容（支持多行或管道）", text: $newCommand)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.03))
    }

    @ViewBuilder
    private func rowView(_ item: PaletteItemKind, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            switch item {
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
        case .snippet(let snippet):
            let session = workspace.activeSession
            if session.shouldShowRawTerminal {
                session.sendInput(runImmediately ? snippet.command + "\r" : snippet.command)
            } else if runImmediately {
                session.executeShellCommand(snippet.command)
            } else {
                session.inputText = snippet.command
            }
            dismiss()

        case .action(_, _, _, _, _, let run):
            run()

        case .bastion(let profile):
            workspace.connectBastion(profile)
            dismiss()

        case .theme(let theme):
            workspace.aiSettings.selectedThemeID = theme.id
            dismiss()
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
