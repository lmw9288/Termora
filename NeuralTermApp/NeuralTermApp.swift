import AppKit
import NeuralTermCore
import SwiftUI

@main
struct NeuralTermApp: App {
    @State private var workspace = WorkspaceStore()
    @State private var showSettingsSheet = false

    var body: some Scene {
        WindowGroup(workspace.activeTab.displayTitle) {
            WorkspaceRootView(
                workspace: workspace,
                showSettingsSheet: $showSettingsSheet
            )
            .preferredColorScheme(.dark)
            .frame(minWidth: 820, minHeight: 540)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建标签页") {
                    workspace.newTab()
                }
                .keyboardShortcut("t", modifiers: .command)
            }

            CommandMenu("分屏与会话") {
                Button("左右分屏") {
                    workspace.splitActivePane(axis: .horizontal)
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("上下分屏") {
                    workspace.splitActivePane(axis: .vertical)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("切换焦点窗格") {
                    workspace.focusNextPane()
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("关闭当前窗格/标签") {
                    workspace.closeActivePane()
                }
                .keyboardShortcut("w", modifiers: .command)

                Divider()

                Button("切换 Block 流 / 经典直通模式") {
                    workspace.activeSession.isClassicRawMode.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("AI 生成命令 (#)") {
                    workspace.activeSession.activateInlineAIHelper()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("中断当前进程 (Ctrl+C)") {
                    workspace.activeSession.sendInterrupt()
                }
                .keyboardShortcut(".", modifiers: .command)

                Divider()

                Button("重启当前 Shell") {
                    workspace.activeSession.restartShell()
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

private struct WorkspaceRootView: View {
    @Bindable var workspace: WorkspaceStore
    @Binding var showSettingsSheet: Bool

    var body: some View {
        ZStack {
            VisualEffectBackdrop(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()

            Color(red: 0.04, green: 0.055, blue: 0.08, opacity: 0.72)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                minimalTabBar
                Divider().opacity(0.18)

                SplitNodeContainerView(
                    node: workspace.activeTab.root,
                    focusedPaneID: workspace.activeTab.focusedPaneID,
                    onFocusPane: { id in
                        workspace.activeTab.focusedPaneID = id
                    }
                )
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            AISettingsSheet(settings: workspace.aiSettings)
        }
    }

    private var minimalTabBar: some View {
        HStack(spacing: 6) {
            // Leave room for macOS traffic-light window controls
            Spacer().frame(width: 68)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(workspace.tabs) { tab in
                        tabPill(tab)
                    }
                }
            }

            Button {
                workspace.newTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(5)
            }
            .buttonStyle(.plain)
            .help("新建标签页 (⌘T)")

            Spacer()

            HStack(spacing: 6) {
                Button {
                    workspace.splitActivePane(axis: .horizontal)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("左右分屏 (⌘D)")

                Button {
                    workspace.splitActivePane(axis: .vertical)
                } label: {
                    Image(systemName: "rectangle.split.1x2")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("上下分屏 (⌘⇧D)")

                Button {
                    workspace.activeSession.isClassicRawMode.toggle()
                } label: {
                    Text(workspace.activeSession.shouldShowRawTerminal ? "经典模式" : "Block 模式")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.07), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("切换视图模式 (⌘\\)")

                Button {
                    showSettingsSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.blue)
                        Text(workspace.aiSettings.modelName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("AI 模型设置 (⌘,)")
            }
            .padding(.trailing, 10)
        }
        .frame(height: 36)
    }

    private func tabPill(_ tab: TerminalTab) -> some View {
        let isSelected = (tab.id == workspace.selectedTabID)
        return HStack(spacing: 6) {
            Circle()
                .fill(tab.focusedSession.isRunning ? Color.green : Color.orange)
                .frame(width: 6, height: 6)

            Text(tab.displayTitle)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)

            if workspace.tabs.count > 1 {
                Button {
                    workspace.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.selectedTabID = tab.id
        }
    }
}

private struct SplitNodeContainerView: View {
    let node: SplitNode
    let focusedPaneID: UUID
    let onFocusPane: (UUID) -> Void

    var body: some View {
        switch node {
        case .leaf(let session):
            TerminalPaneContainerView(
                session: session,
                isFocusedPane: session.id == focusedPaneID,
                onFocused: { onFocusPane(session.id) }
            )
            .overlay(
                Rectangle()
                    .stroke(
                        session.id == focusedPaneID ? Color.blue.opacity(0.28) : Color.clear,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            )

        case .split(_, let axis, let first, let second):
            if axis == .horizontal {
                HSplitView {
                    SplitNodeContainerView(node: first, focusedPaneID: focusedPaneID, onFocusPane: onFocusPane)
                    SplitNodeContainerView(node: second, focusedPaneID: focusedPaneID, onFocusPane: onFocusPane)
                }
            } else {
                VSplitView {
                    SplitNodeContainerView(node: first, focusedPaneID: focusedPaneID, onFocusPane: onFocusPane)
                    SplitNodeContainerView(node: second, focusedPaneID: focusedPaneID, onFocusPane: onFocusPane)
                }
            }
        }
    }
}

private struct TerminalPaneContainerView: View {
    let session: TerminalSessionController
    let isFocusedPane: Bool
    let onFocused: () -> Void

    var body: some View {
        ZStack {
            // Keep PTY canvas mounted in background for startIfNeeded + instant TUI switching
            TerminalCanvasRepresentable(
                session: session,
                isFocusedPane: isFocusedPane,
                onFocused: onFocused
            )
            .opacity(session.shouldShowRawTerminal ? 1 : 0)
            .allowsHitTesting(session.shouldShowRawTerminal)

            if !session.shouldShowRawTerminal {
                VStack(spacing: 0) {
                    BlockFeedView(session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onFocused()
                        }

                    Divider().opacity(0.15)

                    ModernInputEditorView(
                        session: session,
                        isFocusedPane: isFocusedPane,
                        onFocused: onFocused
                    )
                }
            }
        }
    }
}

private struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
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
                Text("支持 OpenAI 兼容接口或本地 Ollama。")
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
