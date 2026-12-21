import AppKit
import NeuralTermCore
import SwiftUI

struct ModernInputEditorView: View {
    @Bindable var session: TerminalSessionController
    let isFocusedPane: Bool
    let onFocused: () -> Void

    @State private var showHistorySearch = false
    @State private var historySearchQuery = ""
    @State private var historySelectedIdx = 0
    @FocusState private var historySearchFocused: Bool

    private var filteredHistoryMatches: [String] {
        var seen = Set<String>()
        var unique: [String] = []
        for cmd in session.commandHistory.reversed() {
            let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            unique.append(trimmed)
        }
        let q = historySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(unique.prefix(8)) }
        return Array(unique.filter { $0.localizedCaseInsensitiveContains(q) }.prefix(8))
    }

    var body: some View {
        let theme = session.settings.activeTheme
        VStack(alignment: .leading, spacing: 6) {
            if showHistorySearch {
                reverseHistorySearchOverlay(theme: theme)
            }

            // Live autocomplete pills + Fish-style ghost accept hint
            if !session.completionSuggestions.isEmpty || (session.ghostCompletionSuffix?.isEmpty == false) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if let ghost = session.ghostCompletionSuffix, !ghost.isEmpty {
                            Button {
                                _ = session.acceptGhostCompletion()
                            } label: {
                                HStack(spacing: 4) {
                                    Text("→ 采纳")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.blue)
                                    Text(session.inputText + ghost)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.blue.opacity(0.32), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("按 → 键或点击直接采纳整条历史命令")
                        }

                        ForEach(session.completionSuggestions, id: \.self) { item in
                            Button {
                                session.applyCompletion(item)
                            } label: {
                                Text(item)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        (theme.isDark ? Color.white : Color.black).opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 22)
            } else {
                // Keep the composer from shifting when candidates arrive or disappear.
                Color.clear
                    .frame(height: 22)
                    .accessibilityHidden(true)
            }

            if let error = session.inlineAIError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        session.inlineAIError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
            }

            // Context bar: cwd + git branch + running indicator
            HStack(spacing: 8) {
                Text(session.activeBastionProfile.map { "SSH · \($0.name.isEmpty ? $0.host : $0.name)" }
                     ?? (session.shouldShowRawTerminal ? "直通终端" : abbreviateHome(session.blockStore.currentDirectory)))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(red: theme.accent.r, green: theme.accent.g, blue: theme.accent.b))
                    .lineLimit(1)

                if let git = session.gitStatus {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10))
                        Text(git.branch + (git.isDirty ? "*" : ""))
                            .font(.system(size: 11, design: .monospaced))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        (git.isDirty ? Color.orange : Color.green).opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(git.isDirty ? Color.orange : Color.green)
                }

                if session.isCommandCurrentlyExecuting {
                    Button {
                        session.sendInterrupt()
                    } label: {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("运行中 · 点此中断 (^C)")
                                .font(.system(size: 10.5))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if session.isGeneratingInlineAI || session.isGeneratingRawAI {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Agent 工作中…")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                } else {
                    HStack(spacing: 6) {
                        Text(session.inputText.isEmpty
                            ? "输入 Shell 命令 · ⇧↩ 换行 · ⌘K 打开 AI 对话"
                            : "将作为 Shell 命令执行")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)

                        Button {
                            withAnimation(.easeInOut(duration: 0.12)) {
                                showHistorySearch.toggle()
                                historySearchQuery = ""
                                historySelectedIdx = 0
                            }
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("搜索历史命令（⌃R）")
                    }
                }
            }
            .padding(.horizontal, 4)

            // Native multi-line NSTextView editor
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                        Text("Shell")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.top, 1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.16), in: Capsule())
                    .foregroundStyle(Color.green)
                    .help("输入 Shell 命令，按 ⌘K 打开右侧 AI 对话")

                    CommandEditorRepresentable(
                        session: session,
                        text: $session.inputText,
                        ghostSuffix: session.ghostCompletionSuffix,
                        focusRequestRevision: session.inputEditorFocusRevision,
                        theme: session.settings.activeTheme,
                        fontSize: session.settings.fontSize,
                        isFocusedPane: isFocusedPane && !session.isSearchBarOpen && !showHistorySearch,
                        onFocused: onFocused,
                        onSubmit: {
                            session.submitInputEditor()
                        },
                        onHistoryUp: {
                            session.navigateHistory(up: true)
                        },
                        onHistoryDown: {
                            session.navigateHistory(up: false)
                        },
                        onTabComplete: {
                            session.triggerTabCompletion()
                        },
                        onAcceptGhost: {
                            session.acceptGhostCompletion()
                        },
                        onDismissCompletions: {
                            if session.ghostCompletionSuffix != nil || !session.completionSuggestions.isEmpty {
                                session.dismissCompletions()
                                return true
                            }
                            return false
                        },
                        onCtrlC: {
                            // A terminal selection must win over the usual Control+C
                            // interrupt, even when focus returned to the composer after
                            // dragging outside the visible viewport.
                            if let canvas = session.terminalCanvasResponder as? TerminalCanvasNSView,
                               canvas.hasSelectableText {
                                canvas.copy(nil)
                                return
                            }
                            if session.inputText.isEmpty || session.isCommandCurrentlyExecuting {
                                session.sendInterrupt()
                            } else {
                                session.inputText = ""
                            }
                        },
                        onCtrlR: {
                            withAnimation(.easeInOut(duration: 0.12)) {
                                showHistorySearch.toggle()
                                historySearchQuery = session.inputText
                                historySelectedIdx = 0
                            }
                        },
                        onCtrlK: {
                            session.isRawCommandOverlayOpen = true
                        },
                        onPassthroughKey: { str in
                            // Only bypass the editor when a foreground interactive UI or
                            // credential prompt needs immediate keystrokes. A persistent
                            // SSH/JumpServer process can stay running at its prompt;
                            // ordinary typing there must remain in the shared composer.
                            let isExplicitAIPrefix = session.inputText.isEmpty && str == "#"
                            let isCredentialPrompt = session.detectedBastionPrompt == .mfa
                                || session.detectedBastionPrompt == .password
                            if !isExplicitAIPrefix
                                && session.isCommandCurrentlyExecuting
                                && session.inputText.isEmpty
                                && (session.blockStore.isAlternateScreenActive || isCredentialPrompt) {
                                session.sendInput(str)
                                return true
                            }
                            return false
                        }
                    )
                    .frame(minHeight: 24, maxHeight: 110)

                    Button {
                        session.submitInputEditor()
                    } label: {
                        Label(
                            "执行",
                            systemImage: "play.fill"
                        )
                        .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)
                    .disabled(session.isCommandCurrentlyExecuting)
                }

            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.78))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        (theme.isDark ? Color.white : Color.black).opacity(isFocusedPane ? 0.22 : 0.10),
                        lineWidth: 1
                    )
            )
            .transaction { $0.animation = nil }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: theme.background.r, green: theme.background.g, blue: theme.background.b, opacity: 0.35))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedFiles(providers)
        }
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            handled = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                let escaped = TerminalCanvasNSView.shellEscapePath(url.path)
                Task { @MainActor in
                    if !session.inputText.isEmpty && !session.inputText.hasSuffix(" ") {
                        session.inputText += " "
                    }
                    session.inputText += escaped + " "
                }
            }
        }
        return handled
    }

    private func reverseHistorySearchOverlay(theme: TerminalTheme) -> some View {
        let matches = filteredHistoryMatches
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.blue)
                TextField("反向搜索历史命令 (↑↓ 选择 · ⏎ 填入 · ⌘⏎ 执行 · Esc 关闭)", text: $historySearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .focused($historySearchFocused)
                    .onSubmit {
                        if matches.indices.contains(historySelectedIdx) {
                            let cmd = matches[historySelectedIdx]
                            let runNow = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
                            showHistorySearch = false
                            if runNow {
                                session.executeShellCommand(cmd)
                            } else {
                                session.inputText = cmd
                            }
                        }
                    }

                Button {
                    showHistorySearch = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if matches.isEmpty {
                Text("无匹配的历史命令")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.offset) { idx, cmd in
                        HStack(spacing: 6) {
                            Text(idx == historySelectedIdx ? "❯" : " ")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(.blue)
                            Text(cmd)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(idx == historySelectedIdx ? Color.blue.opacity(0.18) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showHistorySearch = false
                            session.inputText = cmd
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.blue.opacity(0.42), lineWidth: 1)
        )
        .onAppear {
            historySearchFocused = true
        }
        .onChange(of: historySearchQuery) { _, _ in
            historySelectedIdx = 0
        }
        .onKeyPress(.upArrow) {
            guard !matches.isEmpty else { return .ignored }
            historySelectedIdx = (historySelectedIdx - 1 + matches.count) % matches.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !matches.isEmpty else { return .ignored }
            historySelectedIdx = (historySelectedIdx + 1) % matches.count
            return .handled
        }
        .onKeyPress(.escape) {
            showHistorySearch = false
            return .handled
        }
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

private struct CommandEditorRepresentable: NSViewRepresentable {
    let session: TerminalSessionController
    @Binding var text: String
    let ghostSuffix: String?
    let focusRequestRevision: Int
    let theme: TerminalTheme
    let fontSize: Double
    let isFocusedPane: Bool
    let onFocused: () -> Void
    let onSubmit: () -> Void
    let onHistoryUp: () -> Bool
    let onHistoryDown: () -> Bool
    let onTabComplete: () -> Void
    let onAcceptGhost: () -> Bool
    let onDismissCompletions: () -> Bool
    let onCtrlC: () -> Void
    let onCtrlR: () -> Void
    let onCtrlK: () -> Void
    let onPassthroughKey: (String) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false

        let textView = CommandEditorNSTextView()
        session.inputEditorResponder = textView
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = NSFont(name: "SFMono-Regular", size: CGFloat(fontSize))
            ?? NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        let fg = theme.foreground
        let cur = theme.cursor
        textView.textColor = NSColor(red: fg.r, green: fg.g, blue: fg.b, alpha: 1.0)
        textView.insertionPointColor = NSColor(red: cur.r, green: cur.g, blue: cur.b, alpha: 1.0)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? CommandEditorNSTextView else { return }
        session.inputEditorResponder = textView
        let fg = theme.foreground
        let cur = theme.cursor
        textView.font = NSFont(name: "SFMono-Regular", size: CGFloat(fontSize))
            ?? NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        textView.textColor = NSColor(red: fg.r, green: fg.g, blue: fg.b, alpha: 1.0)
        textView.insertionPointColor = NSColor(red: cur.r, green: cur.g, blue: cur.b, alpha: 1.0)
        if textView.string != text && !textView.hasMarkedText() {
            textView.string = text
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
        if textView.ghostSuffix != ghostSuffix || textView.ghostColor != textView.textColor?.withAlphaComponent(0.36) {
            textView.ghostSuffix = ghostSuffix
            textView.ghostColor = (textView.textColor ?? .labelColor).withAlphaComponent(0.36)
            textView.needsDisplay = true
        }
        if !isFocusedPane {
            context.coordinator.didAutoFocus = false
        } else if context.coordinator.lastFocusRequestRevision != focusRequestRevision {
            context.coordinator.lastFocusRequestRevision = focusRequestRevision
            context.coordinator.didAutoFocus = true
            DispatchQueue.main.async {
                if textView.window?.firstResponder !== textView {
                    textView.window?.makeFirstResponder(textView)
                }
            }
        } else if !context.coordinator.didAutoFocus {
            context.coordinator.didAutoFocus = true
            DispatchQueue.main.async {
                if textView.window?.firstResponder !== textView {
                    textView.window?.makeFirstResponder(textView)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CommandEditorRepresentable
        var didAutoFocus = false
        var lastFocusRequestRevision = 0

        init(_ parent: CommandEditorRepresentable) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocused()
        }
    }
}

private final class CommandEditorNSTextView: NSTextView {
    weak var coordinator: CommandEditorRepresentable.Coordinator?
    var ghostSuffix: String?
    var ghostColor: NSColor = NSColor.secondaryLabelColor.withAlphaComponent(0.45)

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ghost = ghostSuffix,
              !ghost.isEmpty,
              !hasMarkedText(),
              !string.isEmpty,
              !string.contains("\n"),
              let font,
              let layoutManager,
              let textContainer else {
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        let used = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let inset = textContainerInset
        let pad = textContainer.lineFragmentPadding
        let x = inset.width + pad + used.width
        let y = inset.height
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ghostColor
        ]
        (ghost as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
    }

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer else {
            return super.intrinsicContentSize
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        return NSSize(width: NSView.noIntrinsicMetric, height: max(22, ceil(used.height) + 4))
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    override func mouseDown(with event: NSEvent) {
        coordinator?.parent.onFocused()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Don't intercept keys while IME composition is active (e.g., choosing Chinese characters with Enter/Space/Arrows)
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let navigationModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let hasNavigationModifier = !flags.intersection(navigationModifiers).isEmpty

        if flags == .control || flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "c" {
                coordinator?.parent.onCtrlC()
                return
            }
            if chars == "r" {
                coordinator?.parent.onCtrlR()
                return
            }
            if chars == "k" && flags == .control {
                coordinator?.parent.onCtrlK()
                return
            }
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if flags.contains(.shift) || flags.contains(.option) {
                insertNewline(nil)
            } else {
                coordinator?.parent.onSubmit()
            }
            return
        }

        if event.keyCode == 48 && flags.isEmpty { // Tab
            coordinator?.parent.onTabComplete()
            return
        }

        if event.keyCode == 124 && !hasNavigationModifier { // Right arrow at end accepts ghost suggestion
            let sel = selectedRange()
            if sel.length == 0 && sel.location == string.utf16.count,
               coordinator?.parent.onAcceptGhost() == true {
                return
            }
        }

        if event.keyCode == 53 && flags.isEmpty { // Escape dismisses completion UI
            if coordinator?.parent.onDismissCompletions() == true {
                return
            }
        }

        if event.keyCode == 126 && !hasNavigationModifier { // Up arrow
            if coordinator?.parent.onHistoryUp() == true {
                return
            }
        }

        if event.keyCode == 125 && !hasNavigationModifier { // Down arrow
            if coordinator?.parent.onHistoryDown() == true {
                return
            }
        }

        if flags.isEmpty, let chars = event.characters, !chars.isEmpty {
            if coordinator?.parent.onPassthroughKey(chars) == true {
                return
            }
        }

        super.keyDown(with: event)
    }

}
