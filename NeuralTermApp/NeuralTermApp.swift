import AppKit
import NeuralTermCore
import SwiftUI

private struct WindowTitleBarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowTitleBarDragNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class WindowTitleBarDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount >= 2 else {
            // Let AppKit finish the first click so it can recognize the second click.
            super.mouseDown(with: event)
            return
        }

        guard let window, window.isZoomable else { return }
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isZoomable else { return }
            window.performZoom(nil)
        }
    }
}

private final class NeuralTermAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = icon
        } else if let named = NSImage(named: NSImage.Name("AppIcon")) {
            NSApp.applicationIconImage = named
        }

        let info = Bundle.main.infoDictionary ?? [:]
        RuntimeLog.info("app.launch", fields: [
            "version": info["CFBundleShortVersionString"] as? String ?? "unknown",
            "build": info["CFBundleVersion"] as? String ?? "unknown",
            "macos": ProcessInfo.processInfo.operatingSystemVersionString
        ])
    }

    func applicationWillTerminate(_ notification: Notification) {
        RuntimeLog.info("app.terminate")
    }
}

@main
struct NeuralTermApp: App {
    @NSApplicationDelegateAdaptor(NeuralTermAppDelegate.self) private var appDelegate
    @State private var workspace = WorkspaceStore()
    @State private var showSettingsSheet = false
    @State private var showBastionSheet = false
    @State private var showCommandPalette = false

    var body: some Scene {
        WindowGroup(workspace.activeTab.displayTitle) {
            WorkspaceRootView(
                workspace: workspace,
                showSettingsSheet: $showSettingsSheet,
                showBastionSheet: $showBastionSheet,
                showCommandPalette: $showCommandPalette
            )
            .preferredColorScheme(workspace.aiSettings.activeTheme.isDark ? .dark : .light)
            .frame(minWidth: 860, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建标签页") {
                    workspace.newTab()
                }
                .keyboardShortcut("t", modifiers: .command)
            }

            CommandMenu("分屏与堡垒机") {
                Button("命令面板与片段 (Command Palette)...") {
                    showCommandPalette = true
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("堡垒机 / JumpServer 连接管理...") {
                    showBastionSheet = true
                }
                .keyboardShortcut("g", modifiers: .command)

                Divider()

                Button("左右分屏") {
                    workspace.splitActivePane(axis: .horizontal)
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("上下分屏") {
                    workspace.splitActivePane(axis: .vertical)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("切换上一个焦点窗格") {
                    workspace.focusPreviousPane()
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("切换下一个焦点窗格") {
                    workspace.focusNextPane()
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("最大化 / 还原当前窗格") {
                    workspace.toggleActivePaneZoom()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Button("广播输入到同页全部窗格") {
                    workspace.toggleBroadcastInput()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("关闭当前窗格/标签") {
                    workspace.closeActivePane()
                }
                .keyboardShortcut("w", modifiers: .command)

                Divider()

                Button("切换 Block 流 / 纯直通模式") {
                    workspace.activeSession.toggleDisplayMode()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button("终端内查找") {
                    workspace.activeSession.isSearchBarOpen.toggle()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("AI 生成命令") {
                    workspace.activeSession.activateAIHelper()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("中断当前进程 (Ctrl+C)") {
                    workspace.activeSession.sendInterrupt()
                }
                .keyboardShortcut(".", modifiers: .command)

                Button("清屏") {
                    workspace.activeSession.clearTerminal()
                }
                .keyboardShortcut("l", modifiers: .command)

                Divider()

                Button("放大字体") {
                    workspace.aiSettings.adjustFontSize(delta: 1)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("缩小字体") {
                    workspace.aiSettings.adjustFontSize(delta: -1)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置字体大小") {
                    workspace.aiSettings.resetFontSize()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                ForEach(1...9, id: \.self) { idx in
                    Button("切换到标签页 \(idx)") {
                        workspace.selectTab(atOneBasedIndex: idx)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx)")), modifiers: .command)
                }

                Divider()

                Button("重启当前 Shell") {
                    workspace.activeSession.restartShell()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("AI 与终端设置...") {
                    showSettingsSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(after: .help) {
                Button("打开运行日志文件夹") {
                    RuntimeLog.openFolder()
                }
            }
        }
    }
}

private struct WorkspaceRootView: View {
    @Bindable var workspace: WorkspaceStore
    @Binding var showSettingsSheet: Bool
    @Binding var showBastionSheet: Bool
    @Binding var showCommandPalette: Bool
    @State private var showWorkspacePresetsSheet = false

    var body: some View {
        let theme = workspace.aiSettings.activeTheme
        let bg = theme.background
        ZStack {
            VisualEffectBackdrop(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()

            Color(red: bg.r, green: bg.g, blue: bg.b, opacity: workspace.aiSettings.windowOpacity)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                minimalTabBar
                Divider().opacity(0.18)

                if workspace.activeTab.isBroadcastInput && workspace.activeTab.root.allSessions.count > 1 {
                    HStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text("广播输入已开启 · 当前同标签 \(workspace.activeTab.root.allSessions.count) 个窗格正在同步接收键入/粘贴/Ctrl+C")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("关闭广播 (⌘⇧B)") {
                            workspace.toggleBroadcastInput()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.14))
                }

                HStack(spacing: 0) {
                    WorkspaceSessionSidebar(
                        workspace: workspace,
                        showBastionSheet: $showBastionSheet,
                        showWorkspacePresetsSheet: $showWorkspacePresetsSheet
                    )
                    .frame(width: 240)
                    Divider().opacity(0.3)

                    Group {
                        if workspace.activeTab.isPaneZoomed {
                            TerminalPaneContainerView(
                                session: workspace.activeTab.focusedSession,
                                isFocusedPane: true,
                                paneCount: workspace.activeTab.root.allSessions.count,
                                isPaneZoomed: true,
                                onToggleZoom: { workspace.toggleActivePaneZoom() },
                                onClosePane: { workspace.closePane(workspace.activeTab.focusedPaneID) },
                                onFocused: {},
                                onSaveSnippet: { block in
                                    workspace.snippetStore.saveFromCommand(block.command) != nil
                                }
                            )
                            .id(workspace.activeTab.focusedSession.id)
                        } else {
                            SplitNodeContainerView(
                                node: workspace.activeTab.root,
                                focusedPaneID: workspace.activeTab.focusedPaneID,
                                paneCount: workspace.activeTab.root.allSessions.count,
                                isPaneZoomed: workspace.activeTab.isPaneZoomed,
                                onFocusPane: { id in
                                    workspace.activeTab.focusedPaneID = id
                                },
                                onToggleZoom: {
                                    workspace.toggleActivePaneZoom()
                                },
                                onClosePane: { id in
                                    workspace.closePane(id)
                                },
                                onSaveSnippet: { block in
                                    workspace.snippetStore.saveFromCommand(block.command) != nil
                                }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            AISettingsSheet(settings: workspace.aiSettings)
        }
        .sheet(isPresented: $showBastionSheet) {
            BastionProfilesSheet(bastionStore: workspace.bastionStore) { profile in
                workspace.connectBastion(profile)
            }
        }
        .sheet(isPresented: $showWorkspacePresetsSheet) {
            WorkspacePresetsSheet(workspace: workspace)
        }
        .sheet(isPresented: $showCommandPalette) {
            CommandPaletteSheet(
                workspace: workspace,
                showSettingsSheet: $showSettingsSheet,
                showBastionSheet: $showBastionSheet,
                showWorkspacePresetsSheet: $showWorkspacePresetsSheet
            )
        }
        .onChange(of: workspace.activeSession.shouldOpenAISettings) { _, open in
            if open {
                workspace.activeSession.shouldOpenAISettings = false
                showSettingsSheet = true
            }
        }
    }

    private var minimalTabBar: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 68)

            WindowTitleBarDragArea()
                .frame(minWidth: 88, maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)

            HStack(spacing: 6) {
                Button {
                    showCommandPalette = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "command")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text("命令面板")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("打开命令面板与常用片段 (⌘⇧P)")

                Menu {
                    if workspace.bastionStore.profiles.isEmpty {
                        Button {
                            showBastionSheet = true
                        } label: {
                            Label("添加堡垒机配置…", systemImage: "plus")
                        }
                    } else {
                        Section("新建堡垒机会话") {
                            ForEach(workspace.bastionStore.profiles) { profile in
                                Button {
                                    workspace.connectBastion(profile)
                                } label: {
                                    Label(
                                        profile.name.isEmpty ? profile.host : profile.name,
                                        systemImage: "plus"
                                    )
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        showBastionSheet = true
                    } label: {
                        Label("管理连接配置…", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.green)
                        Text("堡垒机")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("新建堡垒机会话或管理连接配置")

                Menu {
                    Section("分屏与布局") {
                        Button {
                            workspace.splitActivePane(axis: .horizontal)
                        } label: {
                            Label("左右分屏", systemImage: "rectangle.split.2x1")
                        }

                        Button {
                            workspace.splitActivePane(axis: .vertical)
                        } label: {
                            Label("上下分屏", systemImage: "rectangle.split.1x2")
                        }

                        if workspace.activeTab.root.allSessions.count > 1 {
                            Button {
                                workspace.toggleActivePaneZoom()
                            } label: {
                                Label(
                                    workspace.activeTab.isPaneZoomed ? "还原当前窗格" : "最大化当前窗格",
                                    systemImage: workspace.activeTab.isPaneZoomed
                                        ? "arrow.down.right.and.arrow.up.left"
                                        : "arrow.up.left.and.arrow.down.right"
                                )
                            }

                            Button {
                                workspace.toggleBroadcastInput()
                            } label: {
                                Label(
                                    workspace.activeTab.isBroadcastInput ? "关闭同步广播" : "同步广播输入",
                                    systemImage: "dot.radiowaves.left.and.right"
                                )
                            }
                        }
                    }

                    Divider()

                    Button {
                        workspace.activeSession.toggleDisplayMode()
                    } label: {
                        Label(
                            workspace.activeSession.shouldShowRawTerminal ? "切换到 Block 模式" : "切换到直通模式",
                            systemImage: "terminal"
                        )
                    }

                    Menu {
                        Section("深色主题") {
                            ForEach(TerminalTheme.darkThemes) { theme in
                                Button {
                                    workspace.aiSettings.selectedThemeID = theme.id
                                } label: {
                                    if workspace.aiSettings.selectedThemeID == theme.id {
                                        Label(theme.name, systemImage: "checkmark")
                                    } else {
                                        Text(theme.name)
                                    }
                                }
                            }
                        }

                        Section("浅色主题") {
                            ForEach(TerminalTheme.lightThemes) { theme in
                                Button {
                                    workspace.aiSettings.selectedThemeID = theme.id
                                } label: {
                                    if workspace.aiSettings.selectedThemeID == theme.id {
                                        Label(theme.name, systemImage: "checkmark")
                                    } else {
                                        Text(theme.name)
                                    }
                                }
                            }
                        }

                        Divider()

                        Button {
                            showSettingsSheet = true
                        } label: {
                            Label("预览主题与透明度…", systemImage: "paintpalette")
                        }
                    } label: {
                        Label("主题 · \(workspace.aiSettings.activeTheme.name)", systemImage: "paintpalette")
                    }

                    Menu {
                        Section("快速切换模型") {
                            ForEach(workspace.aiSettings.selectableModelIDs, id: \.self) { id in
                                Button {
                                    workspace.aiSettings.modelName = id
                                } label: {
                                    if workspace.aiSettings.modelName == id {
                                        Label(id, systemImage: "checkmark")
                                    } else {
                                        Text(id)
                                    }
                                }
                            }
                        }

                        Divider()

                        Button {
                            Task { await workspace.aiSettings.refreshModels() }
                        } label: {
                            Label("刷新可用模型列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Label("AI 模型 · \(workspace.aiSettings.modelName)", systemImage: "sparkles")
                    }

                    Divider()

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Label("AI 与终端设置…", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text("更多")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("分屏、显示模式、主题、模型与设置")
            }
            .padding(.trailing, 10)
        }
        .frame(height: 36)
    }
}

private struct WorkspaceSessionSidebar: View {
    @Bindable var workspace: WorkspaceStore
    @Binding var showBastionSheet: Bool
    @Binding var showWorkspacePresetsSheet: Bool
    @State private var renamingTab: TerminalTab?
    @State private var renameDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 13, weight: .medium))
                Text("会话")
                    .font(.system(size: 13, weight: .semibold))
                Text("\(workspace.tabs.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                Menu {
                    Button {
                        workspace.newTab()
                    } label: {
                        Label("新建终端会话", systemImage: "terminal")
                    }

                    Divider()

                    Button {
                        showWorkspacePresetsSheet = true
                    } label: {
                        Label("工作区预设…", systemImage: "square.stack.3d.up")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(5)
                        .background(Color.primary.opacity(0.055), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("新建终端会话或管理工作区预设")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 13)
            .padding(.top, 13)
            .padding(.bottom, 10)

            Divider().opacity(0.5)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(workspace.tabs) { tab in
                        sessionRow(tab)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 9)
            }

            Divider().opacity(0.5)
            HStack(spacing: 6) {
                Text("点击会话切换")
                Spacer()
                Text("⌘T 新建")
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
        }
        .background(Color.primary.opacity(0.025))
    }

    private func sessionRow(_ tab: TerminalTab) -> some View {
        let isSelected = tab.id == workspace.selectedTabID
        let unreadSession = isSelected ? nil : tab.root.allSessions.first(where: \.hasUnreadCompletion)

        return HStack(spacing: 4) {
            Button {
                workspace.selectedTabID = tab.id
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(tab.focusedSession.isRunning ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(tab.displayTitle)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if tab.root.allSessions.count > 1 {
                        Text("\(tab.root.allSessions.count)")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    if let unreadSession {
                        Circle()
                            .fill(unreadSession.unreadCompletionFailed ? Color.red : Color.blue)
                            .frame(width: 7, height: 7)
                            .help(unreadSession.unreadCompletionFailed ? "后台任务执行失败" : "后台任务已完成")
                    }
                }
                .padding(.leading, 9)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if workspace.tabs.count > 1 {
                Button {
                    workspace.closeTab(tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭会话")
            }
        }
        .padding(.trailing, 4)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035))
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.accentColor.opacity(0.16), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            Button("重命名会话") {
                renameDraft = tab.customTitle ?? tab.displayTitle
                renamingTab = tab
            }
            Button("复制会话") {
                workspace.duplicateTab(tab.id)
            }
            if workspace.tabs.count > 1 {
                Divider()
                Button("关闭其他会话") {
                    workspace.closeOtherTabs(except: tab.id)
                }
                Button("关闭会话", role: .destructive) {
                    workspace.closeTab(tab.id)
                }
            }
        }
        .popover(item: $renamingTab) { target in
            VStack(alignment: .leading, spacing: 10) {
                Text("重命名会话")
                    .font(.caption.weight(.semibold))
                TextField("输入自定义名称（留空恢复自动）", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 210)
                    .onSubmit { saveTitle(target) }
                HStack {
                    Spacer()
                    Button("确定") { saveTitle(target) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(12)
        }
    }

    private func saveTitle(_ tab: TerminalTab) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.customTitle = trimmed.isEmpty ? nil : trimmed
        workspace.saveLayout()
        renamingTab = nil
    }
}

private struct WorkspacePresetsSheet: View {
    @Bindable var workspace: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var nameDraft = ""
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("工作区预设", systemImage: "square.stack.3d.up")
                .font(.title3.weight(.semibold))

            Text("保存当前标签的分屏布局、工作目录、终端模式和堡垒机配置引用；不会保存命令输出或密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("预设名称，例如：生产排查", text: $nameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(savePreset)
                Button("保存当前标签") {
                    savePreset()
                }
                .buttonStyle(.borderedProminent)
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            if workspace.launchPresets.isEmpty {
                ContentUnavailableView(
                    "还没有工作区预设",
                    systemImage: "rectangle.split.2x1",
                    description: Text("保存当前标签后，可从加号菜单或命令面板快速恢复。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(workspace.launchPresets) { preset in
                            presetRow(preset)
                        }
                    }
                }
            }

            HStack {
                Text("SSH 凭据仍由 macOS Keychain 管理。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520, height: 480)
        .onAppear {
            if nameDraft.isEmpty {
                nameDraft = workspace.activeTab.customTitle
                    ?? "工作区 \(workspace.launchPresets.count + 1)"
            }
        }
    }

    private func savePreset() {
        guard let preset = workspace.saveActiveTabAsLaunchPreset(name: nameDraft) else {
            notice = "请输入预设名称。"
            return
        }
        nameDraft = preset.name
        notice = "已保存“\(preset.name)”；同名预设会被更新。"
    }

    @ViewBuilder
    private func presetRow(_ preset: WorkspaceLaunchPreset) -> some View {
        let canLaunch = workspace.canLaunch(preset)
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 14))
                .foregroundStyle(canLaunch ? Color.accentColor : Color.orange)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(preset.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(preset.root.paneCount) 个窗格 · \(preset.root.bastionProfileIDs.count) 个 SSH · \(preset.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                if !canLaunch {
                    Text("引用的堡垒机配置已删除，请重新保存此预设。")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 6)

            Button("打开") {
                guard workspace.launch(preset) else { return }
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!canLaunch)

            Button(role: .destructive) {
                workspace.deleteLaunchPreset(preset.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除工作区预设")
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SplitNodeContainerView: View {
    let node: SplitNode
    let focusedPaneID: UUID
    let paneCount: Int
    let isPaneZoomed: Bool
    let onFocusPane: (UUID) -> Void
    let onToggleZoom: () -> Void
    let onClosePane: (UUID) -> Void
    let onSaveSnippet: (CommandBlock) -> Bool

    var body: some View {
        switch node {
        case .leaf(let session):
            TerminalPaneContainerView(
                session: session,
                isFocusedPane: session.id == focusedPaneID,
                paneCount: paneCount,
                isPaneZoomed: isPaneZoomed,
                onToggleZoom: {
                    onFocusPane(session.id)
                    onToggleZoom()
                },
                onClosePane: {
                    onClosePane(session.id)
                },
                onFocused: { onFocusPane(session.id) },
                onSaveSnippet: onSaveSnippet
            )
            .id(session.id)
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
                    SplitNodeContainerView(
                        node: first,
                        focusedPaneID: focusedPaneID,
                        paneCount: paneCount,
                        isPaneZoomed: isPaneZoomed,
                        onFocusPane: onFocusPane,
                        onToggleZoom: onToggleZoom,
                        onClosePane: onClosePane,
                        onSaveSnippet: onSaveSnippet
                    )
                    SplitNodeContainerView(
                        node: second,
                        focusedPaneID: focusedPaneID,
                        paneCount: paneCount,
                        isPaneZoomed: isPaneZoomed,
                        onFocusPane: onFocusPane,
                        onToggleZoom: onToggleZoom,
                        onClosePane: onClosePane,
                        onSaveSnippet: onSaveSnippet
                    )
                }
            } else {
                VSplitView {
                    SplitNodeContainerView(
                        node: first,
                        focusedPaneID: focusedPaneID,
                        paneCount: paneCount,
                        isPaneZoomed: isPaneZoomed,
                        onFocusPane: onFocusPane,
                        onToggleZoom: onToggleZoom,
                        onClosePane: onClosePane,
                        onSaveSnippet: onSaveSnippet
                    )
                    SplitNodeContainerView(
                        node: second,
                        focusedPaneID: focusedPaneID,
                        paneCount: paneCount,
                        isPaneZoomed: isPaneZoomed,
                        onFocusPane: onFocusPane,
                        onToggleZoom: onToggleZoom,
                        onClosePane: onClosePane,
                        onSaveSnippet: onSaveSnippet
                    )
                }
            }
        }
    }
}

private struct TerminalPaneContainerView: View {
    @Bindable var session: TerminalSessionController
    let isFocusedPane: Bool
    let paneCount: Int
    let isPaneZoomed: Bool
    let onToggleZoom: () -> Void
    let onClosePane: () -> Void
    let onFocused: () -> Void
    let onSaveSnippet: (CommandBlock) -> Bool

    var body: some View {
        VStack(spacing: 0) {
            if paneCount > 1 {
                paneMiniHeader
                Divider().opacity(0.14)
            }

            ZStack(alignment: .topTrailing) {
            // Raw PTY canvas (automatically active for SSH / JumpServer / password / TUI / Classic mode)
            VStack(spacing: 0) {
                if session.shouldShowRawTerminal, let promptBannerKind = session.detectedBastionPrompt {
                    BastionSmartBanner(session: session, kind: promptBannerKind)
                }

                if session.isRawCommandOverlayOpen {
                    HSplitView {
                        rawTerminalCanvas
                            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                        RawScreenAIPanel(session: session)
                            .frame(minWidth: 280, idealWidth: 370, maxWidth: 520, maxHeight: .infinity)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                } else {
                    rawTerminalCanvas
                }

                Divider().opacity(0.15)
                rawModeBottomBar
            }
            .opacity(session.shouldShowRawTerminal ? 1 : 0)
            .allowsHitTesting(session.shouldShowRawTerminal)
            .animation(.easeInOut(duration: 0.18), value: session.isRawCommandOverlayOpen)

            if !session.shouldShowRawTerminal {
                VStack(spacing: 0) {
                    BlockFeedView(session: session, onSaveSnippet: onSaveSnippet)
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

            if session.isSearchBarOpen {
                TerminalSearchBar(session: session)
                    .padding(12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        }
    }

    private var rawTerminalCanvas: some View {
        ZStack(alignment: .bottomTrailing) {
            TerminalCanvasRepresentable(
                session: session,
                isFocusedPane: isFocusedPane,
                onFocused: onFocused
            )

            if session.shouldShowRawTerminal && session.scrollOffset > 0 {
                Button {
                    session.scrollToBottom()
                } label: {
                    Label("已向上回滚 \(session.scrollOffset) 行 · 回到底部", systemImage: "arrow.down.to.line")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThickMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.blue.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var paneMiniHeader: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isFocusedPane ? Color.blue : Color.gray.opacity(0.45))
                .frame(width: 6, height: 6)

            Text(paneTitle)
                .font(.system(size: 10.5, weight: isFocusedPane ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isFocusedPane ? .primary : .secondary)
                .lineLimit(1)

            if let git = session.gitStatus, session.activeBastionProfile == nil {
                Text(git.branch + (git.isDirty ? "*" : ""))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(git.isDirty ? Color.orange : Color.green)
            }

            Spacer()

            Button(action: onToggleZoom) {
                Image(systemName: isPaneZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9.5))
                    .foregroundStyle(isPaneZoomed ? Color.blue : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isPaneZoomed ? "还原分屏 (⌘⇧M)" : "最大化窗格 (⌘⇧M)")

            Button(action: onClosePane) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭此窗格")
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.white.opacity(isFocusedPane ? 0.055 : 0.02))
        .contentShape(Rectangle())
        .onTapGesture {
            onFocused()
        }
    }

    private var paneTitle: String {
        if let profile = session.activeBastionProfile {
            return "SSH · \(profile.name.isEmpty ? profile.host : profile.name)"
        }
        let dir = session.blockStore.currentDirectory
        let home = NSHomeDirectory()
        if dir.hasPrefix(home) {
            let suffix = dir.dropFirst(home.count)
            return suffix.isEmpty ? "~" : "~" + suffix
        }
        return dir
    }

    private var rawModeBottomBar: some View {
        let theme = session.settings.activeTheme
        return HStack(spacing: 8) {
            Button {
                session.toggleInputAIMode()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.isRawCommandOverlayOpen ? "sparkles" : "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                    Text(session.isRawCommandOverlayOpen ? "AI" : "Shell")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    (session.isRawCommandOverlayOpen ? Color.blue : Color.green).opacity(0.16),
                    in: Capsule()
                )
                .foregroundStyle(session.isRawCommandOverlayOpen ? Color.blue : Color.green)
            }
            .buttonStyle(.plain)
            .help("开启 / 收起远程屏幕 AI 助手 (⌘K)")

            Button {
                session.rawAIError = nil
                session.isRawCommandOverlayOpen = true
            } label: {
                HStack(spacing: 6) {
                    Text(session.isRawCommandOverlayOpen
                         ? "AI 已开启：可在右侧基于当前远程屏幕提问或执行诊断…"
                         : "点击此处或按 ⌘K 基于当前远程/堡垒机屏幕问 AI…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(session.isRawCommandOverlayOpen ? .blue : .secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let profile = session.activeBastionProfile {
                Text("SSH · \(profile.name.isEmpty ? profile.host : profile.name)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color(red: theme.surface.r, green: theme.surface.g, blue: theme.surface.b, opacity: 0.72))
    }
}

private struct BastionSmartBanner: View {
    let session: TerminalSessionController
    let kind: BastionPromptKind

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            bannerContent
        }
    }

    @ViewBuilder
    private var bannerContent: some View {
        switch kind {
        case .mfa:
            if let code = session.currentMFACode() {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.blue)
                    Text("检测到 MFA 动态验证")
                        .font(.caption.weight(.medium))
                    Text("\(code.digits)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    Text("(\(code.remainingSeconds)s)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("一键填入并回车") {
                        session.sendCurrentMFACode()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.16))
            }

        case .password:
            if session.savedBastionPassword() != nil {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(.orange)
                    Text("检测到密码输入提示")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("填入 Keychain 密码并回车") {
                        session.sendSavedBastionPassword()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.16))
            }

        case .disconnected:
            if session.activeBastionProfile != nil {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(.red)
                    Text("堡垒机会话已断开")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("一键重连") {
                        session.reconnectBastion()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.16))
            }
        }
    }
}

private struct RawScreenAIPanel: View {
    @Bindable var session: TerminalSessionController
    @FocusState private var isPromptFocused: Bool
    @State private var copiedConversationRecently = false

    private var activeTheme: TerminalTheme { session.settings.activeTheme }
    private var themeSurface: Color { color(from: activeTheme.surface) }
    private var themeBackground: Color { color(from: activeTheme.background) }
    private var themeForeground: Color { color(from: activeTheme.foreground) }
    private var themeAccent: Color { color(from: activeTheme.accent) }
    private var themeMutedForeground: Color { themeForeground.opacity(0.72) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(themeAccent)
                Text("远程 AI")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(themeAccent)

                Text(session.settings.modelName)
                    .font(.system(size: 10.5, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(themeMutedForeground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(themeBackground.opacity(0.72), in: Capsule())

                if session.lastRedactionCount > 0 {
                    Label("已脱敏 \(session.lastRedactionCount) 处", systemImage: "lock.shield")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer()

                if !session.rawConversation.isEmpty {
                    Button {
                        copyToPasteboard(formattedConversation)
                        copiedConversationRecently = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            copiedConversationRecently = false
                        }
                    } label: {
                        Label(
                            copiedConversationRecently ? "已复制" : "复制对话",
                            systemImage: copiedConversationRecently ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("复制当前 AI 对话")

                    Button {
                        session.clearRawConversation()
                    } label: {
                        Label("新对话", systemImage: "trash")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    session.isRawCommandOverlayOpen = false
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(themeMutedForeground)
                }
                .buttonStyle(.plain)
            }

            if !session.rawConversation.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(session.rawConversation) { turn in
                                if turn.role == "user" {
                                    HStack {
                                        Spacer(minLength: 32)
                                        VStack(alignment: .trailing, spacing: 4) {
                                            Text("你")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(themeMutedForeground)
                                            Text(turn.text)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(themeForeground)
                                                .multilineTextAlignment(.leading)
                                                .textSelection(.enabled)
                                                .padding(.horizontal, 11)
                                                .padding(.vertical, 8)
                                                .background(userMessageSurface, in: RoundedRectangle(cornerRadius: 10))
                                        }
                                        .frame(maxWidth: 640, alignment: .trailing)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .id(turn.id)
                                } else {
                                    let replyText = turn.text
                                    let cmd = session.extractSuggestedCommand(from: replyText)
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(themeAccent)
                                            Text("AI 回复")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(themeMutedForeground)
                                        }

                                        Group {
                                            if replyText.isEmpty {
                                                HStack(spacing: 7) {
                                                    ProgressView().controlSize(.mini)
                                                    Text("正在等待 \(session.settings.modelName) 响应…")
                                                        .font(.system(size: 12.5))
                                                        .foregroundStyle(themeMutedForeground)
                                                    Spacer(minLength: 0)
                                                }
                                            } else {
                                                Text(markdownReply(replyText))
                                                    .font(.system(size: 13))
                                                    .lineSpacing(3)
                                                    .foregroundStyle(themeForeground)
                                                    .textSelection(.enabled)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                        .padding(12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(assistantResponseSurface, in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(themeForeground.opacity(activeTheme.isDark ? 0.14 : 0.10), lineWidth: 0.8)
                                        )

                                        if !replyText.isEmpty && !replyText.hasPrefix("思考中…") {
                                            VStack(alignment: .leading, spacing: 8) {
                                                if let cmd {
                                                    VStack(alignment: .leading, spacing: 8) {
                                                        HStack(spacing: 6) {
                                                            Image(systemName: "terminal")
                                                                .font(.system(size: 10, weight: .semibold))
                                                            Text("建议命令")
                                                                .font(.system(size: 10, weight: .semibold))
                                                            Spacer()
                                                        }
                                                        .foregroundStyle(themeMutedForeground)

                                                        Text(cmd)
                                                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                            .foregroundStyle(activeTheme.isDark ? Color.green : Color(red: 0.06, green: 0.43, blue: 0.20))
                                                            .textSelection(.enabled)
                                                            .frame(maxWidth: .infinity, alignment: .leading)

                                                        HStack(spacing: 8) {
                                                            Button("复制命令") {
                                                                copyToPasteboard(cmd)
                                                            }
                                                            .buttonStyle(.bordered)
                                                            .controlSize(.mini)

                                                            Button("填入终端") {
                                                                session.typeRawGeneratedCommand(command: cmd, execute: false)
                                                            }
                                                            .buttonStyle(.bordered)
                                                            .controlSize(.mini)

                                                            Button("直接执行") {
                                                                if let approved = approvedAICommandIfNeeded(cmd, canNormalizeReadOnlyCommand: false) {
                                                                    session.typeRawGeneratedCommand(command: approved, execute: true)
                                                                }
                                                            }
                                                            .buttonStyle(.borderedProminent)
                                                            .controlSize(.mini)

                                                            Spacer()
                                                            copyReplyButton(replyText)
                                                        }
                                                    }
                                                    .padding(10)
                                                    .background(commandSurface, in: RoundedRectangle(cornerRadius: 8))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 8)
                                                            .stroke(themeForeground.opacity(activeTheme.isDark ? 0.12 : 0.10), lineWidth: 0.8)
                                                    )
                                                } else {
                                                    HStack {
                                                        Spacer()
                                                        copyReplyButton(replyText)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .id(turn.id)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: session.rawConversation.last?.text.count ?? 0) { _, _ in
                        if let lastID = session.rawConversation.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                    .onChange(of: session.rawConversation.count) { _, _ in
                        if let lastID = session.rawConversation.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            } else if session.rawAIPromptText.isEmpty && !session.isGeneratingRawAI && session.rawAIError == nil {
                VStack(spacing: 11) {
                    Spacer(minLength: 12)

                    Image(systemName: "sparkles")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(themeAccent)
                    Text("基于当前终端内容提问")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(themeForeground)
                    Text("AI 会参考当前远程屏幕输出，帮你分析问题或整理命令。")
                        .font(.system(size: 11.5))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(themeMutedForeground)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 7) {
                        ForEach(["分析当前屏幕报错", "查找端口占用与进程", "检查磁盘与内存负载"], id: \.self) { quickPrompt in
                            Button {
                                session.rawAIPromptText = quickPrompt
                                session.generateRawScreenCommand()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.up.left")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(themeAccent)
                                    Text(quickPrompt)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(themeForeground)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(themeBackground, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(themeForeground.opacity(0.16), lineWidth: 0.8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 300)

                    Spacer(minLength: 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let error = session.rawAIError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                TextField(
                    session.rawConversation.isEmpty
                        ? "基于当前远程屏幕提问（回车发送）…"
                        : "继续追问（自动附带最新远程屏幕输出，回车发送）…",
                    text: $session.rawAIPromptText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(themeBackground, in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(themeForeground.opacity(0.2), lineWidth: 0.8)
                )
                .focused($isPromptFocused)
                .onSubmit {
                    session.generateRawScreenCommand()
                }

                if session.isGeneratingRawAI {
                    ProgressView().controlSize(.small)
                    Button("停止") {
                        session.cancelAI()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button("发送") {
                        session.generateRawScreenCommand()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(session.rawAIPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(themeSurface)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(themeAccent.opacity(0.38))
                .frame(width: 1)
        }
        .onAppear {
            isPromptFocused = true
        }
        .onKeyPress(.escape) {
            session.isRawCommandOverlayOpen = false
            return .handled
        }
    }

    private func color(from rgba: TerminalColor.RGBA) -> Color {
        Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    private var userMessageSurface: Color {
        themeAccent.opacity(activeTheme.isDark ? 0.19 : 0.10)
    }

    private var assistantResponseSurface: Color {
        activeTheme.isDark
            ? Color(red: 0.09, green: 0.105, blue: 0.14)
            : Color(red: 0.99, green: 0.99, blue: 1.0)
    }

    private var commandSurface: Color {
        activeTheme.isDark
            ? Color(red: 0.055, green: 0.07, blue: 0.09)
            : Color(red: 0.955, green: 0.965, blue: 0.98)
    }

    private var formattedConversation: String {
        session.rawConversation.map { turn in
            let speaker = turn.role == "user" ? "你" : "AI"
            return "## \(speaker)\n\(turn.text)"
        }
        .joined(separator: "\n\n")
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func markdownReply(_ text: String) -> AttributedString {
        guard !session.isGeneratingRawAI else { return AttributedString(text) }
        return (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }

    private func copyReplyButton(_ replyText: String) -> some View {
        Button {
            copyToPasteboard(replyText)
        } label: {
            Label("复制回复", systemImage: "doc.on.doc")
                .font(.system(size: 10.5, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .help("复制此回复")
    }
}

private struct TerminalSearchBar: View {
    @Bindable var session: TerminalSessionController
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField(session.shouldShowRawTerminal ? "查找终端输出…" : "过滤命令块…", text: Binding(
                get: { session.searchQuery },
                set: { session.updateSearch(query: $0) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .frame(width: 170)
            .focused($isSearchFocused)
            .onSubmit {
                session.nextSearchMatch(forward: true)
            }

            if session.shouldShowRawTerminal && !session.searchQuery.isEmpty {
                Text(session.searchMatches.isEmpty
                    ? "0 匹配"
                    : "\(session.activeSearchMatchIndex + 1)/\(session.searchMatches.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    session.nextSearchMatch(forward: false)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .disabled(session.searchMatches.isEmpty)

                Button {
                    session.nextSearchMatch(forward: true)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .disabled(session.searchMatches.isEmpty)
            }

            Button {
                session.closeSearch()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.15), lineWidth: 1)
        )
        .onAppear {
            isSearchFocused = true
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
    @State private var showManualModelInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Termora 设置")
                .font(.title3.weight(.semibold))

            Form {
                Section("深色主题") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(TerminalTheme.darkThemes) { theme in
                            ThemeSwatchCard(
                                theme: theme,
                                isSelected: settings.selectedThemeID == theme.id,
                                onSelect: {
                                    settings.selectedThemeID = theme.id
                                }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("浅色主题") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(TerminalTheme.lightThemes) { theme in
                            ThemeSwatchCard(
                                theme: theme,
                                isSelected: settings.selectedThemeID == theme.id,
                                onSelect: {
                                    settings.selectedThemeID = theme.id
                                }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("外观") {
                    HStack {
                        Text("窗口背景不透明度")
                        Slider(value: $settings.windowOpacity, in: 0.65...1.0, step: 0.02)
                        Text("\(Int(settings.windowOpacity * 100))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                    }

                    Picker("终端字体", selection: $settings.fontName) {
                        ForEach(TerminalFontSupport.options) { font in
                            Text(font.familyName).tag(font.postScriptName)
                        }
                    }
                    Text("agnoster、Powerlevel10k 等主题建议使用 Nerd Font；缺少 Powerline 字形时会自动显示简化符号。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Stepper(value: $settings.fontSize, in: 10...24, step: 0.5) {
                        HStack {
                            Text("终端字号")
                            Spacer()
                            Text(String(format: "%.1f pt", settings.fontSize))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("终端交互策略") {
                    Toggle("新建标签默认纯直通模式（重度 JumpServer/SSH 推荐）", isOn: $settings.defaultRawMode)
                    Toggle("Agent 自动执行只读探测命令（最多 3 步，写入/删除仍需确认）", isOn: $settings.autoRunSafeReadOnlyInAgent)
                }

                Section("AI 模型接口") {
                    HStack(spacing: 8) {
                        Picker("连接配置", selection: Binding(
                            get: { settings.activeProfileID },
                            set: { settings.selectProfile($0) }
                        )) {
                            ForEach(settings.providerProfiles) { profile in
                                Text(profile.name.isEmpty ? "未命名配置" : profile.name)
                                    .tag(profile.id)
                            }
                        }
                        .frame(maxWidth: .infinity)

                        Button {
                            settings.createProfile()
                        } label: {
                            Image(systemName: "plus")
                        }
                        .help("新增独立 AI 连接配置")

                        Button(role: .destructive) {
                            settings.deleteActiveProfile()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .disabled(settings.providerProfiles.count <= 1)
                        .help("删除当前配置及其钥匙串 API Key")
                    }

                    TextField("配置名称", text: $settings.activeProfileName)
                    TextField("Base URL", text: $settings.baseURLString)
                    SecureField("API Key (存入 macOS Keychain，本地 Ollama 可留空)", text: $settings.apiKey)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("切换或添加服务商配置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(AIPreset.allCases) { preset in
                                    Button(preset.rawValue) {
                                        settings.applyPreset(preset)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        Text("每份配置独立保存模型、地址和 Key；Key 仅存于 macOS 钥匙串。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        Picker("选择模型", selection: $settings.modelName) {
                            ForEach(settings.selectableModelIDs, id: \.self) { modelID in
                                Text(modelID).tag(modelID)
                            }
                        }

                        Button {
                            Task { await settings.refreshModels() }
                        } label: {
                            if settings.isLoadingModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("拉取列表", systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(settings.isLoadingModels)

                        Button {
                            Task { await settings.testConnection() }
                        } label: {
                            if settings.isTestingConnection {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("测试连接", systemImage: "bolt.horizontal.fill")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(settings.isTestingConnection)
                    }

                    if let testMsg = settings.connectionTestMessage {
                        Label(
                            testMsg,
                            systemImage: settings.connectionTestSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(settings.connectionTestSucceeded == true ? Color.green : Color.red)
                        .lineLimit(3)
                    }

                    if !settings.discoveredModels.isEmpty {
                        Text("已从接口拉取 \(settings.discoveredModels.count) 个可用模型")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else if let error = settings.modelFetchError {
                        Text("拉取提示（当前使用推荐列表）：\(error)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    } else {
                        Text("点击「拉取列表」可自动读取当前接口或本地 Ollama 的全部模型。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup("使用未列出的自定义模型 ID", isExpanded: $showManualModelInput) {
                        TextField("自定义模型 ID", text: $settings.modelName)
                    }
                    .font(.caption)
                }
            }
            .formStyle(.grouped)

            HStack {
                Text("支持 OpenAI 兼容接口（/v1/models）及本地 Ollama。")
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
        .frame(width: 600, height: 640)
        .task {
            if settings.discoveredModels.isEmpty {
                await settings.refreshModels()
            }
        }
    }
}

private struct ThemeSwatchCard: View {
    let theme: TerminalTheme
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach([1, 2, 3, 4, 5, 6], id: \.self) { idx in
                        let c = theme.ansi16[idx]
                        Circle()
                            .fill(Color(red: c.r, green: c.g, blue: c.b))
                            .frame(width: 8, height: 8)
                    }
                    Spacer()
                }
                Text(theme.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Color(
                        red: theme.foreground.r,
                        green: theme.foreground.g,
                        blue: theme.foreground.b
                    ))
                    .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(red: theme.background.r, green: theme.background.g, blue: theme.background.b),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        isSelected
                            ? Color(red: theme.accent.r, green: theme.accent.g, blue: theme.accent.b)
                            : Color.gray.opacity(0.3),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
