import AppKit
import NeuralTermCore
import SwiftUI

struct AICommandApproval {
    let command: String
    let authorizesConversation: Bool
}

/// Normalizes safe probes and asks once before an unclassified command can run.
@MainActor
func approvedAICommandIfNeeded(
    _ command: String,
    canNormalizeReadOnlyCommand: Bool = true,
    offersConversationAuthorization: Bool = false
) -> AICommandApproval? {
    let normalizedReadOnlyCommand = SafeCommandClassifier.normalizedReadOnlyCommand(command)
    if canNormalizeReadOnlyCommand, let safeCommand = normalizedReadOnlyCommand {
        return AICommandApproval(command: safeCommand, authorizesConversation: false)
    }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = offersConversationAuthorization ? "执行命令并设置本对话权限" : "确认执行此命令？"
    let reason = normalizedReadOnlyCommand == nil
        ? "该命令不在只读自动执行白名单中，可能包含复杂 Shell 语法或修改数据。"
        : "当前终端可能连接到远程或自定义 Shell，无法安全替换为本机系统程序。"
    if offersConversationAuthorization {
        alert.informativeText = "\(reason) 可只执行这一步，也可授权 Agent 在本对话中自动执行后续命令（最多 12 步，可能修改或删除数据；交互式/远程连接命令仍需手动执行）。\n\n\(String(command.prefix(600)))"
        alert.addButton(withTitle: "仅执行这一步")
        alert.addButton(withTitle: "授权本对话并执行")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return AICommandApproval(command: command, authorizesConversation: false)
        case .alertSecondButtonReturn:
            return AICommandApproval(command: command, authorizesConversation: true)
        default:
            return nil
        }
    }

    alert.informativeText = "\(reason) 请检查后再执行：\n\n\(String(command.prefix(600)))"
    alert.addButton(withTitle: "执行")
    alert.addButton(withTitle: "取消")
    return alert.runModal() == .alertFirstButtonReturn
        ? AICommandApproval(command: command, authorizesConversation: false)
        : nil
}

private enum UnifiedFeedItem: Identifiable {
    case command(CommandBlock)
    case ai(AIAssistantBlock)
    case rawTurn(OpenAICompatibleProvider.AIConversationTurn)
    case rawShell(RawShellCommandTurn)

    var id: UUID {
        switch self {
        case .command(let b): return b.id
        case .ai(let a): return a.id
        case .rawTurn(let turn): return turn.id
        case .rawShell(let turn): return turn.id
        }
    }

    @MainActor
    var sortDate: Date {
        switch self {
        case .command(let b): return b.startedAt
        case .ai(let a): return a.updatedAt
        case .rawTurn(let turn): return turn.createdAt
        case .rawShell(let turn): return turn.createdAt
        }
    }
}

private extension CommandBlock {
    var needsStickyHeader: Bool {
        if output.utf8.count > 1_200 { return true }
        guard styledLines.isEmpty else { return styledLines.count > 24 }
        return output.split(maxSplits: 24, whereSeparator: \.isNewline).count > 24
    }
}

private struct StickyCommandHeader: View {
    let block: CommandBlock
    let theme: TerminalTheme
    let isBookmarked: Bool
    let onJumpToBlock: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: block.isFailed ? "exclamationmark.circle.fill" : "terminal.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(block.isFailed ? Color.red : Color.green)

            Text(block.command.isEmpty ? "(command)" : block.command)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 4)

            if isBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.orange)
                    .help("已收藏此命令块")
            }

            if let code = block.exitCode, code != 0 {
                Text("exit \(code)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.red)
            }

            Button(action: onJumpToBlock) {
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help("跳回此命令块开头")
            .accessibilityLabel("跳回此命令块开头")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.98)
        )
        .overlay(alignment: .bottom) {
            (theme.isDark ? Color.white : Color.black).opacity(0.1).frame(height: 1)
        }
    }
}

private struct FeedContentBottomPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = .infinity

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct RawTimelineToolOutput {
    let command: String
    let status: String
    let exitCode: String
    let output: String

    init?(turnText: String) {
        let lines = turnText.components(separatedBy: "\n")
        guard let firstLine = lines.first, firstLine.hasPrefix("命令："),
              let statusIndex = lines.firstIndex(where: { $0.hasPrefix("结果状态：") }),
              let exitCodeIndex = lines.firstIndex(where: { $0.hasPrefix("退出码：") }),
              let outputIndex = lines.firstIndex(of: "终端输出："),
              statusIndex > 0, exitCodeIndex == statusIndex + 1, outputIndex == exitCodeIndex + 1 else {
            return nil
        }

        command = ([String(firstLine.dropFirst("命令：".count))] + Array(lines[1..<statusIndex])).joined(separator: "\n")
        status = String(lines[statusIndex].dropFirst("结果状态：".count))
        exitCode = String(lines[exitCodeIndex].dropFirst("退出码：".count))
        var outputLines = Array(lines.dropFirst(outputIndex + 1))
        if outputLines.last == "请依据输出继续完成用户目标，不要重复执行这条命令。" {
            outputLines.removeLast()
        }
        output = outputLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct AIResponseSegment: Identifiable {
    enum Kind {
        case paragraph
        case command
        case code
    }

    let id: Int
    let kind: Kind
    let text: String
}

private enum AIResponseFormatter {
    private static let commandNames: Set<String> = [
        "apt", "awk", "bash", "brew", "cat", "chmod", "chown", "curl", "df", "dmesg", "docker",
        "du", "echo", "env", "find", "free", "git", "grep", "head", "helm", "ip", "journalctl",
        "jq", "kubectl", "kill", "launchctl", "less", "ln", "ls", "lsblk", "lsof", "make", "mount",
        "nc", "netstat", "nice", "nohup", "npm", "npx", "op", "passwd", "pip", "podman", "printf",
        "ps", "python", "python3", "pwd", "rg", "rm", "rpm", "rsync", "ruby", "scp", "sed", "sh",
        "sort", "sftp", "sleep", "snap", "ss", "ssh", "stat", "sudo", "systemctl", "tail", "tar",
        "tee", "timeout", "top", "touch", "uname", "uptime", "vim", "wg", "which", "whoami", "xargs",
        "yarn", "zsh"
    ]

    static func segments(in source: String) -> [AIResponseSegment] {
        var result: [AIResponseSegment] = []
        var prose = ""
        var fencedLines: [String] = []
        var fencedLanguage = ""
        var inFence = false

        func append(_ kind: AIResponseSegment.Kind, _ text: String) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            result.append(AIResponseSegment(id: result.count, kind: kind, text: value))
        }

        func flushProse() {
            append(.paragraph, prose)
            prose = ""
        }

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inFence {
                    let code = fencedLines.joined(separator: "\n")
                    let language = fencedLanguage.lowercased()
                    let isShell = ["sh", "shell", "bash", "zsh", "fish", "console", "terminal"].contains(language)
                        || (language.isEmpty && looksLikeShellCommand(code))
                    append(isShell ? .command : .code, code)
                    fencedLines = []
                    fencedLanguage = ""
                    inFence = false
                } else {
                    flushProse()
                    fencedLanguage = String(trimmed.dropFirst(3))
                        .split(whereSeparator: \.isWhitespace)
                        .first.map(String.init) ?? ""
                    inFence = true
                }
                continue
            }

            if inFence {
                fencedLines.append(line)
                continue
            }

            guard !trimmed.isEmpty else {
                flushProse()
                continue
            }

            if let (description, command) = splitTrailingCommand(in: line) {
                prose += description
                flushProse()
                append(.command, command)
                continue
            }

            let standalone = strippingListPrefix(from: trimmed)
            if looksLikeShellCommand(standalone) {
                flushProse()
                append(.command, standalone)
                continue
            }

            prose += line + "\n"
        }

        if inFence {
            let code = fencedLines.joined(separator: "\n")
            append(looksLikeShellCommand(code) ? .command : .code, code)
        }
        flushProse()
        return result
    }

    private static func splitTrailingCommand(in line: String) -> (String, String)? {
        for separatorIndex in line.indices where line[separatorIndex] == "：" || line[separatorIndex] == ":" {
            let suffixStart = line.index(after: separatorIndex)
            let candidate = String(line[suffixStart...])
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "`。，；")))
            guard looksLikeShellCommand(candidate) else { continue }
            let description = String(line[..<separatorIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (description, candidate)
        }
        return nil
    }

    private static func strippingListPrefix(from line: String) -> String {
        line.replacingOccurrences(
            of: #"^(?:(?:[-*•])\s+|(?:\d+[.)])\s+|[$❯>]\s+)+"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func looksLikeShellCommand(_ value: String) -> Bool {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, candidate.count <= 8_000 else { return false }
        candidate = strippingListPrefix(from: candidate)
        guard !containsUnquotedCJK(candidate) else { return false }

        let tokenSeparators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "|;&"))
        var tokens = candidate.components(separatedBy: tokenSeparators).filter { !$0.isEmpty }
        while let first = tokens.first, ["sudo", "env", "timeout", "nohup", "nice", "command"].contains(first) {
            tokens.removeFirst()
            while let option = tokens.first, option.hasPrefix("-") { tokens.removeFirst() }
        }
        guard let executable = tokens.first else { return false }
        let normalized = executable
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\"`"))
            .components(separatedBy: "/")
            .last ?? executable
        return commandNames.contains(normalized)
    }

    private static func containsUnquotedCJK(_ value: String) -> Bool {
        var quote: Character?
        var escaped = false

        for character in value {
            if escaped {
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if let activeQuote = quote {
                if character == activeQuote { quote = nil }
                continue
            }
            if character == "'" || character == "\"" || character == "`" {
                quote = character
                continue
            }
            for scalar in character.unicodeScalars {
                switch scalar.value {
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                     0x3040...0x30FF, 0xAC00...0xD7AF:
                    return true
                default:
                    continue
                }
            }
        }
        return false
    }
}

private struct StructuredAIResponseView: View {
    let text: String
    let theme: TerminalTheme
    let isStreaming: Bool
    let onCopy: (String) -> Void
    let onRun: ((String) -> Void)?

    init(
        text: String,
        theme: TerminalTheme,
        isStreaming: Bool,
        onCopy: @escaping (String) -> Void,
        onRun: ((String) -> Void)? = nil
    ) {
        self.text = text
        self.theme = theme
        self.isStreaming = isStreaming
        self.onCopy = onCopy
        self.onRun = onRun
    }

    @State private var copiedSegmentID: Int?

    var body: some View {
        Group {
            if isStreaming {
                Text(text)
                    .font(.system(size: 13.5))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(AIResponseFormatter.segments(in: text)) { segment in
                        switch segment.kind {
                        case .paragraph:
                            let markdown = (try? AttributedString(markdown: segment.text)) ?? AttributedString(segment.text)
                            Text(markdown)
                                .font(.system(size: 13.5))
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .command, .code:
                            codeCard(segment)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(responseSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(foreground.opacity(theme.isDark ? 0.14 : 0.1), lineWidth: 0.8)
        )
    }

    private func codeCard(_ segment: AIResponseSegment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.green)
                Text(segment.kind == .command ? "命令" : "代码")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if segment.kind == .command, let onRun {
                    Button {
                        onRun(segment.text)
                    } label: {
                        Label("执行", systemImage: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.green)
                    .help("直接执行这条命令")
                }

                Button {
                    onCopy(segment.text)
                    copiedSegmentID = segment.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedSegmentID == segment.id { copiedSegmentID = nil }
                    }
                } label: {
                    Label(copiedSegmentID == segment.id ? "已复制" : (segment.kind == .command ? "复制命令" : "复制代码"),
                          systemImage: copiedSegmentID == segment.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(copiedSegmentID == segment.id ? Color.green : Color.blue)
                .help(segment.kind == .command ? "复制这条命令" : "复制这段代码")
            }

            Text(segment.text)
                .font(.system(size: 12.5, design: .monospaced))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(codeSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(foreground.opacity(theme.isDark ? 0.1 : 0.08), lineWidth: 0.7)
        )
    }

    private var foreground: Color {
        Color(red: theme.foreground.r, green: theme.foreground.g, blue: theme.foreground.b, opacity: theme.foreground.a)
    }

    private var responseSurface: Color {
        theme.isDark
            ? Color(red: 0.09, green: 0.105, blue: 0.14)
            : Color(red: 0.99, green: 0.99, blue: 1.0)
    }

    private var codeSurface: Color {
        theme.isDark
            ? Color(red: 0.055, green: 0.07, blue: 0.09)
            : Color(red: 0.945, green: 0.96, blue: 0.98)
    }
}

private struct RawConversationTimelineCard: View {
    let turn: OpenAICompatibleProvider.AIConversationTurn
    let theme: TerminalTheme
    let modelName: String
    let isGenerating: Bool
    let isLatest: Bool
    let onCollapseHistory: () -> Void
    let onCopy: (String) -> Void
    let onRun: ((String) -> Void)?
    let onOpenAIConversation: (() -> Void)?

    init(
        turn: OpenAICompatibleProvider.AIConversationTurn,
        theme: TerminalTheme,
        modelName: String,
        isGenerating: Bool,
        isLatest: Bool,
        onCollapseHistory: @escaping () -> Void,
        onCopy: @escaping (String) -> Void,
        onRun: ((String) -> Void)? = nil,
        onOpenAIConversation: (() -> Void)? = nil
    ) {
        self.turn = turn
        self.theme = theme
        self.modelName = modelName
        self.isGenerating = isGenerating
        self.isLatest = isLatest
        self.onCollapseHistory = onCollapseHistory
        self.onCopy = onCopy
        self.onRun = onRun
        self.onOpenAIConversation = onOpenAIConversation
    }

    @State private var outputExpansionOverride: Bool?
    @State private var responseExpansionOverride: Bool?

    private var isToolOutputExpanded: Bool { outputExpansionOverride ?? isLatest }
    private var isAssistantResponseExpanded: Bool { responseExpansionOverride ?? isLatest }

    private var foreground: Color {
        Color(red: theme.foreground.r, green: theme.foreground.g, blue: theme.foreground.b, opacity: theme.foreground.a)
    }

    private var accent: Color {
        Color(red: theme.accent.r, green: theme.accent.g, blue: theme.accent.b, opacity: theme.accent.a)
    }

    var body: some View {
        Group {
            if turn.role == "user" {
                HStack {
                    Spacer(minLength: 32)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("你")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(turn.text)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(foreground)
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .background(accent.opacity(theme.isDark ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .frame(maxWidth: 720, alignment: .trailing)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else if turn.role == "tool" {
                toolResultCard
            } else {
                assistantCard
            }
        }
        .onChange(of: isLatest) { _, latest in
            if !latest {
                outputExpansionOverride = nil
                responseExpansionOverride = nil
            }
        }
    }

    private var assistantCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("AI", systemImage: "sparkles")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(accent)
            if let onOpenAIConversation {
                Button {
                    onOpenAIConversation()
                } label: {
                    Label("继续 AI 对话", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 9.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
                .help("打开右侧 AI 对话面板")
            }

            if turn.text.isEmpty || (isGenerating && turn.text.hasPrefix("思考中…")) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(turn.text.isEmpty ? "正在等待 \(modelName) 响应…" : turn.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(assistantSurface, in: RoundedRectangle(cornerRadius: 12))
            } else if isAssistantResponseExpanded {
                StructuredAIResponseView(
                    text: turn.text,
                    theme: theme,
                    isStreaming: isGenerating,
                    onCopy: onCopy,
                    onRun: onRun
                )
            } else {
                let attributed = (try? AttributedString(markdown: turn.text)) ?? AttributedString(turn.text)
                Text(attributed)
                    .font(.system(size: 13.5))
                    .lineSpacing(5)
                    .foregroundStyle(foreground)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(15)
                    .background(assistantSurface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(foreground.opacity(theme.isDark ? 0.14 : 0.1), lineWidth: 0.8)
                    )
            }

            if turn.text.count > 260 || turn.text.components(separatedBy: .newlines).count > 4 {
                Button(isAssistantResponseExpanded ? "收起较早回复" : "展开完整回复") {
                    let isCollapsing = isAssistantResponseExpanded
                    responseExpansionOverride = !isAssistantResponseExpanded
                    if isCollapsing && !isLatest {
                        onCollapseHistory()
                    }
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toolResultCard: some View {
        Group {
            if let result = RawTimelineToolOutput(turnText: turn.text) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        Image(systemName: "terminal.fill")
                            .foregroundStyle(.green)
                        Text("执行命令")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(result.status)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(result.status == "已返回" ? Color.green : Color.orange)
                        Text("exit \(result.exitCode)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(result.exitCode == "0" ? Color.green : Color.secondary)
                    }

                    Text(result.command)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(commandSurface, in: RoundedRectangle(cornerRadius: 8))

                    Text(result.output.isEmpty ? "（终端未返回文本输出）" : result.output)
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(foreground)
                        .textSelection(.enabled)
                        .lineLimit(isToolOutputExpanded ? nil : 10)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(commandSurface, in: RoundedRectangle(cornerRadius: 8))

                    if result.output.count > 700 || result.output.components(separatedBy: .newlines).count > 10 {
                        Button(isToolOutputExpanded ? "收起输出" : "展开完整输出") {
                            let isCollapsing = isToolOutputExpanded
                            outputExpansionOverride = !isToolOutputExpanded
                            if isCollapsing && !isLatest {
                                onCollapseHistory()
                            }
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                    }

                    HStack(spacing: 8) {
                        Button("复制命令") { onCopy(result.command) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        Button("复制输出") { onCopy(result.output) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(assistantSurface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(foreground.opacity(theme.isDark ? 0.14 : 0.1), lineWidth: 0.8)
                )
            } else {
                Text(turn.text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(foreground)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(assistantSurface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var assistantSurface: Color {
        theme.isDark
            ? Color(red: 0.09, green: 0.105, blue: 0.14)
            : Color(red: 0.99, green: 0.99, blue: 1.0)
    }

    private var commandSurface: Color {
        theme.isDark
            ? Color(red: 0.055, green: 0.07, blue: 0.09)
            : Color(red: 0.955, green: 0.965, blue: 0.98)
    }
}

private struct CollapsedAIHistoryCard: View {
    let aiBlock: AIAssistantBlock
    let theme: TerminalTheme
    let onExpand: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.blue)
                Text("较早的 AI 回复 · \(aiBlock.modelName)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
                if !aiBlock.observations.isEmpty {
                    Text("\(aiBlock.observations.count) 步")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("展开") { onExpand() }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
            }

            Text(aiBlock.prompt)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(.primary)

            if !aiBlock.responseText.isEmpty {
                Text(aiBlock.responseText)
                    .font(.system(size: 11.5))
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.72),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.blue.opacity(0.18), lineWidth: 0.8)
        )
    }
}

private struct CollapsedCommandHistoryCard: View {
    let block: CommandBlock
    let theme: TerminalTheme
    let onExpand: () -> Void

    private var outputPreview: String? {
        block.output
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { String($0.prefix(180)) }
    }

    private var statusText: String {
        if block.isRunning { return "运行中" }
        if let exitCode = block.exitCode, exitCode != 0 { return "exit \(exitCode)" }
        return "已完成"
    }

    private var statusColor: Color {
        if block.isRunning { return .orange }
        if block.isFailed { return .red }
        return .green
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(block.isFailed ? Color.red : Color.green)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(block.command.isEmpty ? "较早的命令响应" : block.command)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                    Text(statusText)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(statusColor)
                        .fixedSize()
                }

                if let outputPreview {
                    Text(outputPreview)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            Button(action: onExpand) {
                Label("展开旧响应", systemImage: "chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .fixedSize()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.72),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.09), lineWidth: 0.8)
        )
    }
}

struct BlockFeedView: View {
    let session: TerminalSessionController
    var onSaveSnippet: ((CommandBlock) -> Bool)? = nil

    @State private var exportedRecently = false
    @State private var filterFailedOnly = false
    @State private var filterBookmarkedOnly = false
    @State private var isFollowingOutput = true
    @State private var rawConversationCopied = false
    @State private var expandedHistoryItemIDs: Set<UUID> = []

    private var failedBlockCount: Int {
        session.blockStore.blocks.filter(\.isFailed).count
    }

    private var bookmarkedBlockCount: Int {
        session.blockStore.bookmarkedBlockIDs.count
    }

    private var hasActiveTimelineFilter: Bool {
        filterFailedOnly
            || filterBookmarkedOnly
            || (session.isSearchBarOpen && !session.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var timelineItems: [UnifiedFeedItem] {
        var aiCommandBlockIDs = session.aiBlocks.reduce(into: Set<UUID>()) { ids, block in
            ids.formUnion(block.linkedCommandBlockIDs)
        }
        aiCommandBlockIDs.formUnion(session.rawConversation.compactMap(\.linkedCommandBlockID))
        let cmdItems = session.blockStore.blocks
            .filter {
                !aiCommandBlockIDs.contains($0.id)
                    && (!filterFailedOnly || $0.isFailed)
                    && (!filterBookmarkedOnly || session.blockStore.bookmarkedBlockIDs.contains($0.id))
            }
            .map { UnifiedFeedItem.command($0) }
        let aiItems = (filterFailedOnly || filterBookmarkedOnly) ? [] : session.aiBlocks.map { UnifiedFeedItem.ai($0) }
        let rawItems = (filterFailedOnly || filterBookmarkedOnly) ? [] : session.rawConversation.map { UnifiedFeedItem.rawTurn($0) }
        let rawShellItems = (filterFailedOnly || filterBookmarkedOnly) ? [] : session.rawShellCommandTurns.map { UnifiedFeedItem.rawShell($0) }
        let all = (cmdItems + aiItems + rawItems + rawShellItems).sorted { $0.sortDate < $1.sortDate }
        let query = session.isSearchBarOpen ? session.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard !query.isEmpty else { return all }
        return all.filter { item in
            switch item {
            case .command(let b):
                return b.command.localizedCaseInsensitiveContains(query)
                    || b.output.localizedCaseInsensitiveContains(query)
                    || b.cwd.localizedCaseInsensitiveContains(query)
            case .ai(let a):
                return a.prompt.localizedCaseInsensitiveContains(query)
                    || a.responseText.localizedCaseInsensitiveContains(query)
                    || a.observations.contains {
                        $0.command.localizedCaseInsensitiveContains(query)
                            || $0.output.localizedCaseInsensitiveContains(query)
                    }
            case .rawTurn(let turn):
                return turn.text.localizedCaseInsensitiveContains(query)
                    || (turn.screenContext?.localizedCaseInsensitiveContains(query) ?? false)
            case .rawShell(let turn):
                return turn.command.localizedCaseInsensitiveContains(query)
                    || turn.output.localizedCaseInsensitiveContains(query)
            }
        }
    }

    private var formattedRawConversation: String {
        session.rawConversation.map { turn in
            let speaker = turn.role == "user" ? "你" : (turn.role == "tool" ? "命令执行" : "AI")
            return "## \(speaker)\n\(turn.text)"
        }
        .joined(separator: "\n\n")
    }

    private var rawConversationLastTextLength: Int {
        session.rawConversation.last?.text.count ?? 0
    }

    private func scrollFeedToBottom(using proxy: ScrollViewProxy) {
        guard isFollowingOutput else { return }
        proxy.scrollTo("bottom-anchor", anchor: .bottom)
    }

    private func returnToLatest(using proxy: ScrollViewProxy) {
        isFollowingOutput = true
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
    }

    var body: some View {
        // CommandBlock is a value nested inside BlockStore.blocks. Track its explicit
        // revision so row updates (output and completion state) invalidate this feed.
        let _ = session.blockStore.blocksRevision
        let items = timelineItems
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
                    if items.isEmpty && !hasActiveTimelineFilter {
                        welcomeHeader
                    } else {
                        HStack(spacing: 8) {
                            Text("共 \(items.count) 条记录")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)

                            if !session.blockStore.blocks.isEmpty {
                                Button {
                                    session.navigateCommandBlock(older: true)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 9, weight: .semibold))
                                        .frame(width: 20, height: 20)
                                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .help("定位上一条命令 (⌘⌥↑)")
                                .accessibilityLabel("定位上一条命令")

                                Button {
                                    session.navigateCommandBlock(older: false)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .frame(width: 20, height: 20)
                                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .help("定位下一条命令 (⌘⌥↓)")
                                .accessibilityLabel("定位下一条命令")
                            }

                            if failedBlockCount > 0 || filterFailedOnly {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.12)) {
                                        filterFailedOnly.toggle()
                                    }
                                } label: {
                                    Label(
                                        filterFailedOnly ? "仅看失败 (\(failedBlockCount)) · 点此全部显示" : "仅看失败 (\(failedBlockCount))",
                                        systemImage: "exclamationmark.circle"
                                    )
                                    .font(.system(size: 10.5, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        (filterFailedOnly ? Color.red : Color.orange).opacity(filterFailedOnly ? 0.22 : 0.12),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(filterFailedOnly ? Color.red : Color.orange)
                                }
                                .buttonStyle(.plain)
                            }

                            if bookmarkedBlockCount > 0 || filterBookmarkedOnly {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.12)) {
                                        filterBookmarkedOnly.toggle()
                                    }
                                } label: {
                                    Label(
                                        filterBookmarkedOnly ? "仅看收藏 (\(bookmarkedBlockCount)) · 显示全部" : "收藏 (\(bookmarkedBlockCount))",
                                        systemImage: filterBookmarkedOnly ? "bookmark.fill" : "bookmark"
                                    )
                                    .font(.system(size: 10.5, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        (filterBookmarkedOnly ? Color.orange : Color.primary).opacity(filterBookmarkedOnly ? 0.2 : 0.06),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(filterBookmarkedOnly ? Color.orange : Color.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            if session.shouldShowRawTerminal && session.isRawCommandOverlayOpen {
                                Button {
                                    session.isRawCommandOverlayOpen = false
                                } label: {
                                    Label("终端画面", systemImage: "rectangle.inset.filled")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("切回实时终端画面")
                            }

                            if !session.rawConversation.isEmpty {
                                Button {
                                    copyToPasteboard(formattedRawConversation)
                                    rawConversationCopied = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                        rawConversationCopied = false
                                    }
                                } label: {
                                    Label(
                                        rawConversationCopied ? "已复制 AI 对话" : "复制 AI 对话",
                                        systemImage: rawConversationCopied ? "checkmark" : "doc.on.doc"
                                    )
                                    .font(.system(size: 10.5, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    session.clearRawConversation()
                                } label: {
                                    Label("新对话", systemImage: "plus")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                copyToPasteboard(session.exportSessionAsMarkdown())
                                exportedRecently = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    exportedRecently = false
                                }
                            } label: {
                                Label(
                                    exportedRecently ? "已复制 Markdown ✓" : "导出 Markdown",
                                    systemImage: exportedRecently ? "checkmark.circle.fill" : "doc.richtext"
                                )
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (exportedRecently ? Color.green : Color.primary).opacity(exportedRecently ? 0.16 : 0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(exportedRecently ? Color.green : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("导出当前会话命令、输出与 AI 诊断为 Markdown")
                        }

                        ForEach(items) { item in
                            let isLatestItem = item.id == items.last?.id
                            switch item {
                            case .command(let block):
                                if isLatestItem || expandedHistoryItemIDs.contains(block.id) {
                                    Section {
                                        VStack(spacing: 4) {
                                            if !isLatestItem {
                                                HStack {
                                                    Spacer()
                                                    Button {
                                                        _ = withAnimation(.easeInOut(duration: 0.15)) {
                                                            expandedHistoryItemIDs.remove(block.id)
                                                        }
                                                        returnToLatest(using: proxy)
                                                    } label: {
                                                        Label("收起较早响应", systemImage: "chevron.up")
                                                            .font(.system(size: 10, weight: .medium))
                                                    }
                                                    .buttonStyle(.plain)
                                                    .foregroundStyle(.blue)
                                                }
                                            }

                                            commandBlockCard(
                                                block,
                                                showsCommandInCard: !block.needsStickyHeader,
                                                isLatest: isLatestItem,
                                                onCollapseHistory: { returnToLatest(using: proxy) }
                                            )
                                        }
                                    } header: {
                                        if block.needsStickyHeader {
                                            StickyCommandHeader(
                                                block: block,
                                                theme: session.settings.activeTheme,
                                                isBookmarked: session.blockStore.isBookmarked(block.id),
                                                onJumpToBlock: {
                                                    withAnimation(.easeOut(duration: 0.18)) {
                                                        proxy.scrollTo(block.id, anchor: .top)
                                                    }
                                                }
                                            )
                                        } else {
                                            EmptyView()
                                        }
                                    }
                                    .id(block.id)
                                } else {
                                    CollapsedCommandHistoryCard(
                                        block: block,
                                        theme: session.settings.activeTheme,
                                        onExpand: {
                                            _ = withAnimation(.easeInOut(duration: 0.15)) {
                                                expandedHistoryItemIDs.insert(block.id)
                                            }
                                        }
                                    )
                                    .id(block.id)
                                }

                            case .ai(let aiBlock):
                                if isLatestItem || aiBlock.isLoading || expandedHistoryItemIDs.contains(aiBlock.id) {
                                    VStack(spacing: 4) {
                                        if !isLatestItem {
                                            HStack {
                                                Spacer()
                                                Button {
                                                    withAnimation(.easeInOut(duration: 0.15)) {
                                                        expandedHistoryItemIDs.subtract([aiBlock.id])
                                                    }
                                                    returnToLatest(using: proxy)
                                                } label: {
                                                    Label("收起较早回复", systemImage: "chevron.up")
                                                        .font(.system(size: 10, weight: .medium))
                                                }
                                                .buttonStyle(.plain)
                                                .foregroundStyle(.blue)
                                            }
                                        }
                                        aiAssistantCard(aiBlock)
                                    }
                                    .id(aiBlock.id)
                                } else {
                                    CollapsedAIHistoryCard(
                                        aiBlock: aiBlock,
                                        theme: session.settings.activeTheme,
                                        onExpand: {
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                expandedHistoryItemIDs.formUnion([aiBlock.id])
                                            }
                                        }
                                    )
                                    .id(aiBlock.id)
                                }

                            case .rawTurn(let turn):
                                if !turn.text.isEmpty {
                                    RawConversationTimelineCard(
                                        turn: turn,
                                        theme: session.settings.activeTheme,
                                        modelName: session.settings.modelName,
                                        isGenerating: session.isGeneratingRawAI,
                                        isLatest: isLatestItem,
                                        onCollapseHistory: { returnToLatest(using: proxy) },
                                        onCopy: copyToPasteboard,
                                        onRun: runRawTimelineCommand,
                                        onOpenAIConversation: { session.isRawCommandOverlayOpen = true }
                                    )
                                    .id(turn.id)
                                }

                            case .rawShell(let turn):
                                let resultText = "命令：\(turn.command)\n结果状态：\(turn.completed ? "已返回" : "状态未确认")\n退出码：未知\n终端输出：\n\(turn.output)"
                                let displayTurn = OpenAICompatibleProvider.AIConversationTurn(
                                    id: turn.id,
                                    role: "tool",
                                    text: resultText,
                                    createdAt: turn.createdAt
                                )
                                RawConversationTimelineCard(
                                    turn: displayTurn,
                                    theme: session.settings.activeTheme,
                                    modelName: session.settings.modelName,
                                    isGenerating: false,
                                    isLatest: isLatestItem,
                                    onCollapseHistory: { returnToLatest(using: proxy) },
                                    onCopy: copyToPasteboard,
                                    onRun: runRawTimelineCommand,
                                    onOpenAIConversation: { session.isRawCommandOverlayOpen = true }
                                )
                                .id(turn.id)
                            }
                        }

                        if items.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: filterBookmarkedOnly ? "bookmark" : "checkmark.seal.fill")
                                    .foregroundStyle(filterBookmarkedOnly ? Color.orange : Color.green)
                                Text(emptyFilterMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("查看全部记录") {
                                    filterFailedOnly = false
                                    filterBookmarkedOnly = false
                                    session.searchQuery = ""
                                    session.isSearchBarOpen = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    Color.clear
                        .frame(height: 4)
                        .id("bottom-anchor")
                }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(width: max(200, geo.size.width), alignment: .leading)
                    .background {
                        GeometryReader { contentGeometry in
                            Color.clear.preference(
                                key: FeedContentBottomPreferenceKey.self,
                                value: contentGeometry.frame(in: .named("block-feed-scroll")).maxY
                            )
                        }
                    }
                }
                .coordinateSpace(name: "block-feed-scroll")
                .onPreferenceChange(FeedContentBottomPreferenceKey.self) { bottomY in
                    isFollowingOutput = bottomY <= geo.size.height + 56
                }
                .onChange(of: items.last?.id) { _, lastItemID in
                    guard lastItemID != nil else { return }
                    // Keep the newest response visible at the bottom. Any older
                    // cards the user had expanded collapse again when a new item
                    // arrives, so the timeline does not grow upward over the
                    // current command result.
                    withAnimation(.easeInOut(duration: 0.15)) {
                        expandedHistoryItemIDs.removeAll()
                    }
                    // A newly submitted command is the user's current task. Move
                    // to its result even if the previous feed position was stale
                    // (for example after restoring a session or opening a long
                    // multi-line command card).
                    isFollowingOutput = true
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: items.count) { _, _ in
                    guard isFollowingOutput else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: session.commandBlockNavigationRevision) { _, _ in
                    guard let targetID = session.selectedCommandBlockID,
                          items.contains(where: { $0.id == targetID }) else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
                .onChange(of: session.blockStore.blocks.last?.output.count ?? 0) { _, _ in
                    guard isFollowingOutput else { return }
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
                .onChange(of: session.aiBlocks.last?.responseText.count ?? 0) { _, _ in
                    guard isFollowingOutput else { return }
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
                .onChange(of: session.aiBlocks.last?.updatedAt) { _, _ in
                    guard isFollowingOutput else { return }
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
                .onChange(of: rawConversationLastTextLength) { _, _ in
                    scrollFeedToBottom(using: proxy)
                }
        }
        }
    }

    private var emptyFilterMessage: String {
        if filterBookmarkedOnly && filterFailedOnly { return "当前筛选下没有收藏的失败命令" }
        if filterBookmarkedOnly { return "当前会话还没有收藏的命令块" }
        if filterFailedOnly { return "当前会话暂无失败的命令块" }
        return "没有找到匹配的命令或输出"
    }

    private func runRawTimelineCommand(_ command: String) {
        guard let approved = approvedAICommandIfNeeded(command) else { return }
        session.typeRawGeneratedCommand(command: approved.command, execute: true)
    }

    private func aiAssistantCard(_ aiBlock: AIAssistantBlock) -> some View {
        AIAssistantBlockCard(
            aiBlock: aiBlock,
            theme: session.settings.activeTheme,
            suggestedCommand: session.extractSuggestedCommand(from: aiBlock.responseText),
            onFillCommand: { cmd in
                session.inputText = cmd
            },
            onRunCommand: { cmd in
                if let approved = approvedAICommandIfNeeded(cmd) {
                    if approved.authorizesConversation {
                        aiBlock.allowsAutomaticCommands = true
                    }
                    session.runSuggestedCommand(for: aiBlock, command: approved.command)
                }
            },
            onRunAgentStep: { cmd, authorizeConversation in
                session.runAgentStep(
                    for: aiBlock,
                    command: cmd,
                    authorizeRemainingCommands: authorizeConversation
                )
            },
            onFollowUp: { followUp in
                session.continueAgentFollowUp(for: aiBlock, followUp: followUp)
            },
            onStop: {
                session.cancelAI()
            },
            onCopyResponse: {
                copyToPasteboard(aiBlock.responseText)
            },
            onCopyCode: copyToPasteboard,
            onOpenSettings: {
                session.shouldOpenAISettings = true
            },
            onDismiss: {
                session.dismissAIBlock(aiBlock.id)
            }
        )
    }

    private func commandBlockCard(
        _ block: CommandBlock,
        showsCommandInCard: Bool,
        isLatest: Bool,
        onCollapseHistory: @escaping () -> Void
    ) -> some View {
        InPlaceCommandBlockCard(
            block: block,
            theme: session.settings.activeTheme,
            fontSize: session.settings.fontSize,
            diagnosis: session.diagnoses[block.id],
            showsCommandInCard: showsCommandInCard,
            isLatest: isLatest,
            onCollapseHistory: onCollapseHistory,
            isNavigationSelected: session.selectedCommandBlockID == block.id,
            onCopyCommand: {
                copyToPasteboard(block.command)
            },
            onCopyOutput: {
                copyToPasteboard(block.output)
            },
            onCopyBlock: {
                let command = block.command.trimmingCharacters(in: .whitespacesAndNewlines)
                copyToPasteboard(command.isEmpty ? block.output : "$ \(command)\n\(block.output)")
            },
            onRerun: {
                session.executeShellCommand(block.command)
            },
            onDiagnose: {
                session.diagnose(block: block)
            },
            onDismissDiagnosis: {
                session.dismissDiagnosis(for: block.id)
            },
            onFillSuggestedCommand: { cmd in
                session.inputText = cmd
            },
            onSaveSnippet: onSaveSnippet.map { handler in
                { handler(block) }
            },
            isBookmarked: session.blockStore.isBookmarked(block.id),
            onToggleBookmark: {
                session.blockStore.toggleBookmark(for: block.id)
            }
        )
        // A CommandBlock is a value nested in BlockStore's observed array. Force
        // the row to materialize its output view when the first output arrives;
        // this avoids leaving a completed command card visually empty after its
        // initial, output-free render.
        .id("\(block.id.uuidString)-\(block.output.isEmpty ? "empty" : "has-output")")
    }

    private var welcomeHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(.blue)
                Text("Termora")
                    .font(.system(size: 14, weight: .semibold))
                Text("macOS Native · OSC 133 Blocks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("在下方输入框运行 Shell 命令；按 ⌘K 打开 AI 对话。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                starterChip("ls -la")
                starterChip("git status")
                starterChip("# 查看占用 8080 端口的进程", fillOnly: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func starterChip(_ text: String, fillOnly: Bool = false) -> some View {
        Button {
            if fillOnly {
                session.inputText = text
            } else {
                session.executeShellCommand(text)
            }
        } label: {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func copyToPasteboard(_ text: String) {
        ClipboardText.write(text)
    }
}

private struct InPlaceCommandBlockCard: View {
    let block: CommandBlock
    let theme: TerminalTheme
    let fontSize: Double
    let diagnosis: BlockDiagnosisState?
    let showsCommandInCard: Bool
    let isLatest: Bool
    let onCollapseHistory: () -> Void
    let isNavigationSelected: Bool
    let onCopyCommand: () -> Void
    let onCopyOutput: () -> Void
    let onCopyBlock: () -> Void
    let onRerun: () -> Void
    let onDiagnose: () -> Void
    let onDismissDiagnosis: () -> Void
    let onFillSuggestedCommand: (String) -> Void
    var onSaveSnippet: (() -> Bool)? = nil
    let isBookmarked: Bool
    let onToggleBookmark: () -> Void

    @State private var isHovered = false
    @State private var outputExpansionOverride: Bool?
    @State private var isOutputFilterOpen = false
    @State private var outputFilterQuery = ""
    @State private var debouncedOutputFilterQuery = ""
    @State private var savedSnippetRecently = false

    private let collapseThresholdLines = 24

    private var isOutputExpanded: Bool { outputExpansionOverride ?? isLatest }

    var body: some View {
        let totalOutputLineCount = renderedLineCount
        let query = outputFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filterPending = !query.isEmpty && query != debouncedOutputFilterQuery
        let outputLines = query.isEmpty
            ? renderedLines(limit: isOutputExpanded ? nil : collapseThresholdLines)
            : filteredRenderedLines

        VStack(alignment: .leading, spacing: 8) {
            // Header row: directory + command + status + hover actions
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(abbreviateHome(block.cwd))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                        .help("已收藏此命令块")
                }

                Spacer(minLength: 8)

                if isHovered || block.isFailed {
                    hoverToolbar
                }

                statusPill
            }

            if showsCommandInCard {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("❯")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(block.isFailed ? Color.red : Color.green)
                    Text(block.command.isEmpty ? "(command)" : block.command)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }

            // Styled ANSI output
            if totalOutputLineCount > 0 {
                if isOutputFilterOpen {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("筛选此命令的输出行…", text: $outputFilterQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                        if !outputFilterQuery.isEmpty {
                            if filterPending {
                                ProgressView()
                                    .controlSize(.mini)
                                    .help("正在筛选输出")
                            } else {
                                Text("\(outputLines.count)/\(totalOutputLineCount) 行")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                outputFilterQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("清除输出筛选")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 2)
                }

                if outputLines.isEmpty {
                    Label("没有匹配的输出行", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    let displayed = isOutputExpanded ? outputLines : Array(outputLines.prefix(collapseThresholdLines))
                    Text(buildAttributedOutput(from: displayed))
                        .font(.system(size: max(11, fontSize - 1), design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }

                if totalOutputLineCount > collapseThresholdLines {
                    Button {
                        let isCollapsing = isOutputExpanded
                        withAnimation(.easeInOut(duration: 0.15)) {
                            outputExpansionOverride = !isCollapsing
                        }
                        if isCollapsing && !isLatest {
                            onCollapseHistory()
                        }
                    } label: {
                        Text(isOutputExpanded ? "收起输出" : "展开全部 \(totalOutputLineCount) 行输出…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Inline AI diagnosis right inside the block
            if let diagnosis {
                InlineDiagnosisCard(
                    diagnosis: diagnosis,
                    onDismiss: onDismissDiagnosis,
                    onFillCommand: onFillSuggestedCommand
                )
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(blockBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isNavigationSelected ? Color.blue.opacity(0.78) : borderColor,
                    lineWidth: isNavigationSelected ? 1.6 : 1
                )
        )
        .onChange(of: isLatest) { _, latest in
            if !latest {
                outputExpansionOverride = nil
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .task(id: outputFilterQuery) {
            let query = outputFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                debouncedOutputFilterQuery = ""
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            debouncedOutputFilterQuery = query
        }
        .contextMenu {
            Button(
                isBookmarked ? "取消收藏命令块" : "收藏命令块",
                systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
            ) {
                onToggleBookmark()
            }
            Divider()
            Button("复制命令", systemImage: "terminal", action: onCopyCommand)
            if !block.output.isEmpty {
                Button("复制输出", systemImage: "doc.text", action: onCopyOutput)
                Button("复制命令和输出", systemImage: "doc.on.doc", action: onCopyBlock)
            }
            Button(
                isOutputFilterOpen ? "关闭输出筛选" : "筛选此命令的输出",
                systemImage: "line.3.horizontal.decrease"
            ) {
                toggleOutputFilter()
            }
            if let onSaveSnippet, !block.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("收藏为命令片段", systemImage: "star") {
                    _ = onSaveSnippet()
                }
            }
            Divider()
            Button("重新执行", systemImage: "arrow.clockwise", action: onRerun)
        }
    }

    private var blockBackground: Color {
        if block.isFailed {
            return Color.red.opacity(theme.isDark ? 0.07 : 0.08)
        }
        let s = theme.surface
        return Color(red: s.r, green: s.g, blue: s.b, opacity: isHovered ? 0.65 : 0.42)
    }

    private var borderColor: Color {
        if block.isFailed {
            return Color.red.opacity(0.32)
        }
        if block.isRunning {
            let a = theme.accent
            return Color(red: a.r, green: a.g, blue: a.b, opacity: 0.45)
        }
        return (theme.isDark ? Color.white : Color.black).opacity(isHovered ? 0.16 : 0.08)
    }

    private var hoverToolbar: some View {
        HStack(spacing: 6) {
            if isHovered {
                iconButton("terminal", help: "重新执行", action: onRerun)
                iconButton(
                    isBookmarked ? "bookmark.fill" : "bookmark",
                    help: isBookmarked ? "取消收藏命令块" : "收藏命令块",
                    tint: isBookmarked ? .orange : .secondary,
                    action: onToggleBookmark
                )
                if !block.output.isEmpty {
                    iconButton(
                        "line.3.horizontal.decrease",
                        help: isOutputFilterOpen ? "收起输出筛选" : "筛选输出行",
                        action: toggleOutputFilter
                    )
                }
                if let onSaveSnippet, !block.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        if onSaveSnippet() {
                            savedSnippetRecently = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                savedSnippetRecently = false
                            }
                        }
                    } label: {
                        Image(systemName: savedSnippetRecently ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundStyle(savedSnippetRecently ? Color.orange : Color.secondary)
                            .padding(4)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .help("收藏为命令片段 (可在 ⌘⇧P 中快速调用)")
                }
                iconButton("doc.on.doc", help: "复制命令", action: onCopyCommand)
                if !block.output.isEmpty {
                    iconButton("doc.text", help: "复制输出", action: onCopyOutput)
                }
            }

            if block.isFailed {
                Button(action: onRerun) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text("重试")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .help("重新执行此失败命令")
            }

            Button(action: onDiagnose) {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                    if block.isFailed {
                        Text("AI 诊断")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    (block.isFailed ? Color.red : Color.blue).opacity(0.18),
                    in: Capsule()
                )
                .foregroundStyle(block.isFailed ? Color.red : Color.blue)
            }
            .buttonStyle(.plain)
            .help("使用 AI 诊断或解释此命令")
        }
    }

    private func iconButton(
        _ systemName: String,
        help: String,
        tint: Color = .secondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .padding(4)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private var statusPill: some View {
        if block.isRunning {
            TimelineView(.periodic(from: block.startedAt, by: 0.2)) { ctx in
                let elapsed = max(0, ctx.date.timeIntervalSince(block.startedAt))
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(elapsed >= 0.2 ? String(format: "运行中 %.1fs", elapsed) : "运行中")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.blue)
                }
            }
        } else {
            HStack(spacing: 6) {
                if let duration = block.duration, duration >= 0.05 {
                    Text(String(format: "%.2fs", duration))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let code = block.exitCode, code != 0 {
                    Text("exit \(code)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.22), in: Capsule())
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var renderedLineCount: Int {
        if !block.styledLines.isEmpty { return block.styledLines.count }
        guard !block.output.isEmpty else { return 0 }
        return block.output.reduce(into: 1) { count, character in
            if character.isNewline { count += 1 }
        }
    }

    private func renderedLines(limit: Int? = nil) -> [[ANSISegment]] {
        if !block.styledLines.isEmpty {
            guard let limit else { return block.styledLines }
            return Array(block.styledLines.prefix(limit))
        }
        if block.output.isEmpty {
            return []
        }
        if let limit {
            return block.output
                .split(maxSplits: limit, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .prefix(limit)
                .map { [ANSISegment(text: String($0))] }
        }
        return block.output.components(separatedBy: .newlines).map { [ANSISegment(text: $0)] }
    }

    private var filteredRenderedLines: [[ANSISegment]] {
        let query = debouncedOutputFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return renderedLines(limit: isOutputExpanded ? nil : collapseThresholdLines)
        }
        return renderedLines().filter { line in
            if line.count == 1 {
                return line[0].text.localizedCaseInsensitiveContains(query)
            }
            return line.map(\.text).joined().localizedCaseInsensitiveContains(query)
        }
    }

    private func toggleOutputFilter() {
        withAnimation(.easeInOut(duration: 0.12)) {
            isOutputFilterOpen.toggle()
            if !isOutputFilterOpen {
                outputFilterQuery = ""
            }
        }
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func buildAttributedOutput(from lines: [[ANSISegment]]) -> AttributedString {
        var result = AttributedString()
        for (lineIdx, row) in lines.enumerated() {
            if lineIdx > 0 {
                result.append(AttributedString("\n"))
            }
            for seg in row where !seg.text.isEmpty {
                var attrStr = AttributedString(seg.text)
                let isInverse = seg.attributes.contains(.inverse)
                let fgColor = isInverse ? seg.bg : seg.fg
                let rgba = fgColor.resolveRGBA(isForeground: !isInverse, theme: theme)
                let alpha = seg.attributes.contains(.dim) ? 0.55 : 1.0
                attrStr.foregroundColor = Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: alpha)

                if seg.bg != .defaultBackground || isInverse {
                    let bgColor = isInverse ? seg.fg : seg.bg
                    let bgRGBA = bgColor.resolveRGBA(isForeground: isInverse, theme: theme)
                    attrStr.backgroundColor = Color(red: bgRGBA.r, green: bgRGBA.g, blue: bgRGBA.b)
                }
                if seg.attributes.contains(.bold) {
                    attrStr.inlinePresentationIntent = .stronglyEmphasized
                }
                if seg.attributes.contains(.italic) {
                    attrStr.inlinePresentationIntent = .emphasized
                }
                if seg.attributes.contains(.underline) {
                    attrStr.underlineStyle = .single
                }
                if seg.text.contains("http"), let detector = Self.linkDetector {
                    let nsText = seg.text as NSString
                    for match in detector.matches(in: seg.text, range: NSRange(location: 0, length: nsText.length)) {
                        guard let url = match.url,
                              url.scheme == "http" || url.scheme == "https",
                              let strRange = Range(match.range, in: seg.text),
                              let lower = AttributedString.Index(strRange.lowerBound, within: attrStr),
                              let upper = AttributedString.Index(strRange.upperBound, within: attrStr) else {
                            continue
                        }
                        attrStr[lower..<upper].link = url
                        attrStr[lower..<upper].underlineStyle = .single
                    }
                }
                result.append(attrStr)
            }
        }
        return result
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            let suffix = path.dropFirst(home.count)
            return suffix.isEmpty ? "~" : "~" + suffix
        }
        return path
    }
}

private struct InlineDiagnosisCard: View {
    let diagnosis: BlockDiagnosisState
    let onDismiss: () -> Void
    let onFillCommand: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.blue)
                Text("AI 诊断")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                if diagnosis.redactionCount > 0 {
                    Text("已脱敏 \(diagnosis.redactionCount) 处密钥")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Spacer()
                if diagnosis.isLoading {
                    ProgressView().controlSize(.mini)
                }
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let error = diagnosis.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text(diagnosis.text.isEmpty ? "正在结合目录、Git 状态与错误输出分析…" : diagnosis.text)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let suggested = extractCodeBlock(diagnosis.text), !suggested.isEmpty {
                Button {
                    onFillCommand(suggested)
                } label: {
                    Label("填入修复命令到输入框", systemImage: "arrow.turn.down.left")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.blue.opacity(0.25), lineWidth: 1)
        )
    }

    private func extractCodeBlock(_ markdown: String) -> String? {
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
}

private struct AIAssistantBlockCard: View {
    let aiBlock: AIAssistantBlock
    let theme: TerminalTheme
    let suggestedCommand: String?
    let onFillCommand: (String) -> Void
    let onRunCommand: (String) -> Void
    let onRunAgentStep: (String, Bool) -> Void
    let onFollowUp: (String) -> Void
    let onStop: () -> Void
    let onCopyResponse: () -> Void
    let onCopyCode: (String) -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @State private var followUpText = ""
    @State private var copiedRecently = false
    @State private var expandedExecutionOutputs: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.blue)
                Text("AI Agent · \(aiBlock.modelName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)

                if !aiBlock.observations.isEmpty {
                    Text("已执行 \(aiBlock.observations.count) 步")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                }

                if aiBlock.redactionCount > 0 {
                    Text("已脱敏 \(aiBlock.redactionCount) 处密钥")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }

                if aiBlock.allowsAutomaticCommands {
                    Button {
                        aiBlock.allowsAutomaticCommands = false
                    } label: {
                        Label("本对话自动操作", systemImage: "bolt.fill")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                    .help("点击撤销本对话的自动命令授权")
                }

                Spacer()

                if aiBlock.isLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(aiBlock.thinkingChars > 0 && aiBlock.responseText.isEmpty ? "思考中 (\(aiBlock.thinkingChars) 字)…" : "分析中…")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                        Button("停止") {
                            onStop()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                } else if !aiBlock.responseText.isEmpty {
                    Button {
                        onCopyResponse()
                        copiedRecently = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedRecently = false
                        }
                    } label: {
                        Image(systemName: copiedRecently ? "checkmark" : "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(copiedRecently ? Color.green : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制 AI 回复")
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if aiBlock.turns.count <= 2 {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("#")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.blue)
                    Text(aiBlock.prompt)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }

                if let error = aiBlock.errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .textSelection(.enabled)

                        Button("检查 AI 模型与接口设置") {
                            onOpenSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                } else if !aiBlock.responseText.isEmpty {
                    if aiBlock.isLoading {
                        Text(aiBlock.responseText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(responseSurface, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        StructuredAIResponseView(
                            text: aiBlock.responseText,
                            theme: theme,
                            isStreaming: false,
                            onCopy: onCopyCode,
                            onRun: onRunCommand
                        )
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(aiBlock.turns) { turn in
                        if let observationIndex = aiBlock.observationTurnIndexes[turn.id],
                           aiBlock.observations.indices.contains(observationIndex) {
                            executionObservationCard(
                                index: observationIndex,
                                observation: aiBlock.observations[observationIndex]
                            )
                        } else if turn.role == "user" {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("你:")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(.blue)
                                Text(turn.text)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                            .padding(.top, 2)
                        } else if !turn.text.isEmpty {
                            if aiBlock.isLoading {
                                Text(turn.text)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(responseSurface, in: RoundedRectangle(cornerRadius: 6))
                            } else {
                                StructuredAIResponseView(
                                    text: turn.text,
                                    theme: theme,
                                    isStreaming: false,
                                    onCopy: onCopyCode,
                                    onRun: onRunCommand
                                )
                            }
                        }
                    }

                    if let error = aiBlock.errorMessage {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(error)
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                                .textSelection(.enabled)

                            Button("检查 AI 模型与接口设置") {
                                onOpenSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            if let pendingCommand = aiBlock.pendingCommand {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text("正在执行")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(pendingCommand)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(responseSurface, in: RoundedRectangle(cornerRadius: 7))
            }

            if !aiBlock.isLoading, let cmd = suggestedCommand {
                let isReadOnly = SafeCommandClassifier.isSafeReadOnly(cmd)
                HStack(spacing: 8) {
                    Text(isReadOnly ? "只读命令" : (aiBlock.allowsAutomaticCommands ? "本轮已授权" : "需确认命令"))
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isReadOnly ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                        .foregroundStyle(isReadOnly ? Color.green : Color.orange)

                    Button {
                        let requiresManualReview = SafeCommandClassifier.requiresManualReview(cmd)
                        if aiBlock.allowsAutomaticCommands && !isReadOnly && !requiresManualReview {
                            onRunAgentStep(cmd, true)
                        } else if let approved = approvedAICommandIfNeeded(
                            cmd,
                            offersConversationAuthorization: !isReadOnly && !requiresManualReview
                        ) {
                            onRunAgentStep(approved.command, approved.authorizesConversation)
                        }
                    } label: {
                        Label("执行并反馈给 AI", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        if let approved = approvedAICommandIfNeeded(cmd) {
                            onRunCommand(approved.command)
                        }
                    } label: {
                        Label("仅执行", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        onFillCommand(cmd)
                    } label: {
                        Label("填入输入框", systemImage: "arrow.turn.down.left")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !aiBlock.isLoading && (!aiBlock.responseText.isEmpty || aiBlock.turns.count >= 2) {
                HStack(spacing: 6) {
                    TextField("继续追问（如：只显示最近 10 行日志）…", text: $followUpText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(inputSurface, in: RoundedRectangle(cornerRadius: 6))
                        .onSubmit {
                            let q = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !q.isEmpty else { return }
                            followUpText = ""
                            onFollowUp(q)
                        }
                    Button("追问") {
                        let q = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        followUpText = ""
                        onFollowUp(q)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 2)
            } else if aiBlock.isLoading && aiBlock.responseText.isEmpty {
                Text(aiBlock.thinkingChars > 0 ? "模型思考中，请稍候…" : "已发送请求，等待 \(aiBlock.modelName) 响应…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.blue.opacity(0.3), lineWidth: 1)
        )
    }

    private var responseSurface: Color {
        theme.isDark
            ? Color(red: 0.055, green: 0.07, blue: 0.095).opacity(0.96)
            : Color(red: 0.985, green: 0.99, blue: 1.0).opacity(0.98)
    }

    private func executionObservationCard(
        index: Int,
        observation: OpenAICompatibleProvider.AgentObservation
    ) -> some View {
        let isExpanded = expandedExecutionOutputs.contains(index)
        let outputLines = observation.output.components(separatedBy: .newlines).count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.green)
                Text("执行步骤 \(index + 1)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(observation.command)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if let exitCode = observation.exitCode {
                    Text("exit \(exitCode)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(exitCode == 0 ? Color.green : Color.red)
                }
            }

            Text(observation.output.isEmpty ? "（无输出）" : observation.output)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineLimit(isExpanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)

            if outputLines > 4 {
                Button(isExpanded ? "收起输出" : "展开全部输出") {
                    if isExpanded {
                        expandedExecutionOutputs.remove(index)
                    } else {
                        expandedExecutionOutputs.insert(index)
                    }
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(responseSurface, in: RoundedRectangle(cornerRadius: 7))
    }

    private var inputSurface: Color {
        theme.isDark
            ? Color(red: 0.035, green: 0.045, blue: 0.06).opacity(0.98)
            : Color.white.opacity(0.99)
    }

    private var cardSurface: Color {
        theme.isDark
            ? Color(red: 0.09, green: 0.12, blue: 0.18).opacity(0.97)
            : Color(red: 0.93, green: 0.96, blue: 1.0).opacity(0.99)
    }
}
