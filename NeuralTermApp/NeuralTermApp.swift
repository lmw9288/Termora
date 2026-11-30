import NeuralTermCore
import SwiftUI

@main
struct NeuralTermApp: App {
    @State private var aiSettings = AISettingsModel()
    @State private var session: TerminalSessionController
    @State private var showBlocksSidebar = true
    @State private var showSettingsSheet = false

    init() {
        let settings = AISettingsModel()
        _aiSettings = State(initialValue: settings)
        _session = State(initialValue: TerminalSessionController(settings: settings))
    }

    var body: some Scene {
        WindowGroup(session.title) {
            MainTerminalWorkspace(
                session: session,
                aiSettings: aiSettings,
                showBlocksSidebar: $showBlocksSidebar,
                showSettingsSheet: $showSettingsSheet
            )
            .preferredColorScheme(.dark)
            .frame(minWidth: 960, minHeight: 620)
        }
        .commands {
            CommandMenu("NeuralTerm") {
                Button("AI 生成命令") {
                    session.toggleCommandBar()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button(showBlocksSidebar ? "隐藏 Command Blocks" : "显示 Command Blocks") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showBlocksSidebar.toggle()
                    }
                }
                .keyboardShortcut("b", modifiers: .command)

                Divider()

                Button("重启 Shell 会话") {
                    session.restartShell()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("AI 模型与密钥设置...") {
                    showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

private struct MainTerminalWorkspace: View {
    @Bindable var session: TerminalSessionController
    @Bindable var aiSettings: AISettingsModel
    @Binding var showBlocksSidebar: Bool
    @Binding var showSettingsSheet: Bool

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar
            Divider().opacity(0.25)

            HSplitView {
                ZStack(alignment: .bottom) {
                    TerminalCanvasRepresentable(session: session)
                        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)

                    if session.isCommandBarOpen {
                        AICommandBarOverlay(session: session)
                            .padding(16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }

                if showBlocksSidebar && !session.blockStore.isAlternateScreenActive {
                    CommandBlocksSidebar(session: session)
                        .frame(minWidth: 280, idealWidth: 330, maxWidth: 440)
                }
            }
        }
        .background(Color(nsColor: NSColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 1)))
        .sheet(isPresented: $showSettingsSheet) {
            AISettingsSheet(settings: aiSettings)
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(session.isRunning ? Color.green : Color.orange)
                .frame(width: 8, height: 8)

            Text(abbreviateHome(session.blockStore.currentDirectory))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if session.blockStore.isAlternateScreenActive {
                Text("TUI 全屏模式")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.22), in: Capsule())
                    .foregroundStyle(.purple)
            }

            Spacer()

            Button {
                session.toggleCommandBar()
            } label: {
                Label("AI 命令 (⌘K)", systemImage: "sparkles")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                showSettingsSheet = true
            } label: {
                Label(aiSettings.modelName, systemImage: "cpu")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showBlocksSidebar.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.borderless)
            .help("切换 Command Blocks 侧边栏 (⌘B)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct AICommandBarOverlay: View {
    @Bindable var session: TerminalSessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.blue)
                TextField("用自然语言描述你想执行的 zsh 命令...", text: $session.aiPromptText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit {
                        session.generateCommand()
                    }

                if session.isGeneratingCommand {
                    ProgressView().controlSize(.small)
                } else {
                    Button("生成") {
                        session.generateCommand()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button {
                    session.isCommandBarOpen = false
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let error = session.aiErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !session.generatedCommand.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.generatedCommand)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                        .textSelection(.enabled)

                    HStack {
                        if session.lastRedactionCount > 0 {
                            Text("已脱敏 \(session.lastRedactionCount) 处密钥")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                        Button("仅填入命令行") {
                            session.insertGeneratedCommandIntoTerminal(execute: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("填入并执行") {
                            session.insertGeneratedCommandIntoTerminal(execute: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.blue.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}

private struct AISettingsSheet: View {
    @Bindable var settings: AISettingsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("NeuralTerm AI 设置")
                .font(.title3.weight(.semibold))

            HStack(spacing: 8) {
                ForEach(AIPreset.allCases) { preset in
                    Button(preset.rawValue) {
                        settings.applyPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Form {
                TextField("Base URL", text: $settings.baseURLString)
                TextField("Model", text: $settings.modelName)
                SecureField("API Key (存入 macOS Keychain)", text: $settings.apiKey)
            }
            .formStyle(.grouped)

            HStack {
                Text("支持任何 OpenAI 兼容接口或本地 Ollama。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
