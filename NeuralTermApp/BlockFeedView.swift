import AppKit
import NeuralTermCore
import SwiftUI

/// Returns a normalized safe command, or asks before returning an unclassified command.
@MainActor
func approvedAICommandIfNeeded(_ command: String, canNormalizeReadOnlyCommand: Bool = true) -> String? {
    let normalizedReadOnlyCommand = SafeCommandClassifier.normalizedReadOnlyCommand(command)
    if canNormalizeReadOnlyCommand, let safeCommand = normalizedReadOnlyCommand {
        return safeCommand
    }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "确认执行此命令？"
    let reason = normalizedReadOnlyCommand == nil
        ? "该命令不在只读自动执行白名单中，可能包含复杂 Shell 语法或修改数据。"
        : "当前终端可能连接到远程或自定义 Shell，无法安全替换为本机系统程序。"
    alert.informativeText = "\(reason) 请检查后再执行：\n\n\(String(command.prefix(600)))"
    alert.addButton(withTitle: "执行")
    alert.addButton(withTitle: "取消")
    return alert.runModal() == .alertFirstButtonReturn ? command : nil
}

private enum UnifiedFeedItem: Identifiable {
    case command(CommandBlock)
    case ai(AIAssistantBlock)

    var id: UUID {
        switch self {
        case .command(let b): return b.id
        case .ai(let a): return a.id
        }
    }

    @MainActor
    var sortDate: Date {
        switch self {
        case .command(let b): return b.startedAt
        case .ai(let a): return a.createdAt
        }
    }
}

struct BlockFeedView: View {
    let session: TerminalSessionController
    var onSaveSnippet: ((CommandBlock) -> Bool)? = nil

    @State private var exportedRecently = false
    @State private var filterFailedOnly = false

    private var failedBlockCount: Int {
        session.blockStore.blocks.filter(\.isFailed).count
    }

    private var timelineItems: [UnifiedFeedItem] {
        let cmdItems = session.blockStore.blocks
            .filter { !filterFailedOnly || $0.isFailed }
            .map { UnifiedFeedItem.command($0) }
        let aiItems = filterFailedOnly ? [] : session.aiBlocks.map { UnifiedFeedItem.ai($0) }
        let all = (cmdItems + aiItems).sorted { $0.sortDate < $1.sortDate }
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
            }
        }
    }

    var body: some View {
        let items = timelineItems
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty && !filterFailedOnly {
                        welcomeHeader
                    } else {
                        HStack(spacing: 8) {
                            Text("共 \(items.count) 条记录")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)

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

                            Spacer()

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
                            switch item {
                            case .command(let block):
                                InPlaceCommandBlockCard(
                                    block: block,
                                    theme: session.settings.activeTheme,
                                    fontSize: session.settings.fontSize,
                                    diagnosis: session.diagnoses[block.id],
                                    onCopyCommand: {
                                        copyToPasteboard(block.command)
                                    },
                                    onCopyOutput: {
                                        copyToPasteboard(block.output)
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
                                    }
                                )
                                .id(block.id)

                            case .ai(let aiBlock):
                                AIAssistantBlockCard(
                                    aiBlock: aiBlock,
                                    theme: session.settings.activeTheme,
                                    suggestedCommand: session.extractSuggestedCommand(from: aiBlock.responseText),
                                    onFillCommand: { cmd in
                                        session.inputText = cmd
                                    },
                                    onRunCommand: { cmd in
                                        session.executeShellCommand(cmd)
                                    },
                                    onRunAgentStep: { cmd in
                                        session.runAgentStep(for: aiBlock, command: cmd)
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
                                    onOpenSettings: {
                                        session.shouldOpenAISettings = true
                                    },
                                    onDismiss: {
                                        session.dismissAIBlock(aiBlock.id)
                                    }
                                )
                                .id(aiBlock.id)
                            }
                        }

                        if items.isEmpty && filterFailedOnly {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                                Text("当前会话暂无失败的命令块")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("查看全部记录") {
                                    filterFailedOnly = false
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
                }
                .onChange(of: items.count) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: session.blockStore.blocks.last?.output.count ?? 0) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
            .onChange(of: session.aiBlocks.last?.responseText.count ?? 0) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
            .onChange(of: session.aiBlocks.last?.updatedAt) { _, _ in
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
        }
        }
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

            Text("在下方输入框运行命令，或以 `#` 开头直接用自然语言生成 zsh 命令。")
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct InPlaceCommandBlockCard: View {
    let block: CommandBlock
    let theme: TerminalTheme
    let fontSize: Double
    let diagnosis: BlockDiagnosisState?
    let onCopyCommand: () -> Void
    let onCopyOutput: () -> Void
    let onRerun: () -> Void
    let onDiagnose: () -> Void
    let onDismissDiagnosis: () -> Void
    let onFillSuggestedCommand: (String) -> Void
    var onSaveSnippet: (() -> Bool)? = nil

    @State private var isHovered = false
    @State private var isExpanded = false
    @State private var savedSnippetRecently = false

    private let collapseThresholdLines = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header row: directory + command + status + hover actions
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(abbreviateHome(block.cwd))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if isHovered || block.isFailed {
                    hoverToolbar
                }

                statusPill
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("❯")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(block.isFailed ? Color.red : Color.green)
                Text(block.command.isEmpty ? "(command)" : block.command)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }

            // Styled ANSI output
            if !renderedLines.isEmpty {
                let displayed = isExpanded ? renderedLines : Array(renderedLines.prefix(collapseThresholdLines))
                Text(buildAttributedOutput(from: displayed))
                    .font(.system(size: max(11, fontSize - 1), design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)

                if renderedLines.count > collapseThresholdLines {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Text(isExpanded ? "收起输出" : "展开全部 \(renderedLines.count) 行输出…")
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
                .stroke(borderColor, lineWidth: 1)
        )
        .onHover { hovering in
            isHovered = hovering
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

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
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

    private var renderedLines: [[ANSISegment]] {
        if !block.styledLines.isEmpty {
            return block.styledLines
        }
        if block.output.isEmpty {
            return []
        }
        return block.output.components(separatedBy: .newlines).map { [ANSISegment(text: $0)] }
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
    let onRunAgentStep: (String) -> Void
    let onFollowUp: (String) -> Void
    let onStop: () -> Void
    let onCopyResponse: () -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @State private var followUpText = ""
    @State private var copiedRecently = false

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
                    Text(aiBlock.responseText)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(responseSurface, in: RoundedRectangle(cornerRadius: 6))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(aiBlock.turns) { turn in
                        if turn.role == "user" {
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
                            Text(turn.text)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(responseSurface, in: RoundedRectangle(cornerRadius: 6))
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

            if !aiBlock.isLoading, let cmd = suggestedCommand {
                let isReadOnly = SafeCommandClassifier.isSafeReadOnly(cmd)
                HStack(spacing: 8) {
                    Text(isReadOnly ? "只读命令" : "需确认命令")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isReadOnly ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                        .foregroundStyle(isReadOnly ? Color.green : Color.orange)

                    Button {
                        if let approved = approvedAICommandIfNeeded(cmd) {
                            onRunAgentStep(approved)
                        }
                    } label: {
                        Label("执行并反馈给 AI", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        if let approved = approvedAICommandIfNeeded(cmd) {
                            onRunCommand(approved)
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
