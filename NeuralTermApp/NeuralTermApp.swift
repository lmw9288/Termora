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
        guard let window, window.styleMask.contains(.resizable), event.clickCount >= 2 else {
            // Let AppKit finish the first click so it can recognize the second click.
            super.mouseDown(with: event)
            return
        }

        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            (NSApp.delegate as? NeuralTermAppDelegate)?.toggleWindowMaximize(window)
        }
    }
}

@MainActor
private final class NeuralTermAppDelegate: NSObject, NSApplicationDelegate {
    private var titleBarMouseDownMonitor: Any?
    private let restoreFrames = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()

    func applicationDidFinishLaunching(_ notification: Notification) {
        titleBarMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard event.clickCount == 2, let window = event.window else { return event }
            let locationInWindow = event.locationInWindow
            let windowReference = Unmanaged.passUnretained(window)

            let didHandle = MainActor.assumeIsolated { [weak self] in
                guard let self,
                      self.isInNativeTitleBar(at: locationInWindow, of: windowReference.takeUnretainedValue()) else {
                    return false
                }

                self.toggleWindowMaximize(windowReference.takeUnretainedValue())
                return true
            }

            return didHandle ? nil : event
        }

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

    func toggleWindowMaximize(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }

        let targetFrame = screen.visibleFrame
        if framesMatch(window.frame, targetFrame),
           let restoreFrame = restoreFrames.object(forKey: window)?.rectValue {
            restoreFrames.removeObject(forKey: window)
            window.setFrame(restoreFrame, display: true, animate: true)
        } else {
            restoreFrames.setObject(NSValue(rect: window.frame), forKey: window)
            window.setFrame(targetFrame, display: true, animate: true)
        }
    }

    private func isInNativeTitleBar(at locationInWindow: NSPoint, of window: NSWindow) -> Bool {
        let titleBarHeight = window.frame.height - window.contentLayoutRect.height
        guard titleBarHeight > 0 else { return false }

        let screenPoint = window.convertPoint(toScreen: locationInWindow)
        guard screenPoint.y >= window.frame.maxY - titleBarHeight else { return false }

        for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(buttonType) else { continue }
            let buttonFrame = button.convert(button.bounds, to: nil)
            if buttonFrame.contains(locationInWindow) { return false }
        }

        return true
    }

    private func framesMatch(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 2
            && abs(lhs.minY - rhs.minY) < 2
            && abs(lhs.width - rhs.width) < 2
            && abs(lhs.height - rhs.height) < 2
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

                Button("重新打开已关闭会话") {
                    workspace.reopenRecentlyClosedTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!workspace.canReopenRecentlyClosedTab)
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

                Button("终端内查找") {
                    workspace.activeSession.isSearchBarOpen.toggle()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("打开 AI 对话") {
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

                Button("定位上一条命令") {
                    workspace.activeSession.navigateCommandBlock(older: true)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(workspace.activeSession.shouldShowRawTerminal || workspace.activeSession.blockStore.blocks.isEmpty)

                Button("定位下一条命令") {
                    workspace.activeSession.navigateCommandBlock(older: false)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(workspace.activeSession.shouldShowRawTerminal || workspace.activeSession.blockStore.blocks.isEmpty)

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

            GeometryReader { geometry in
                let isCompact = geometry.size.width < 1_024
                let sidebarWidth = min(max(geometry.size.width * 0.22, 190), 280)

                VStack(spacing: 0) {
                    minimalTabBar(isCompact: isCompact)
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
                        .frame(width: sidebarWidth)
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
                                    onMoveTabIntoSplit: { sourceTabID, targetPaneID, axis, insertBefore in
                                        workspace.moveTabIntoSplit(
                                            sourceTabID,
                                            beside: targetPaneID,
                                            axis: axis,
                                            insertBefore: insertBefore
                                        )
                                    },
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
                                    onMoveTabIntoSplit: { sourceTabID, targetPaneID, axis, insertBefore in
                                        workspace.moveTabIntoSplit(
                                            sourceTabID,
                                            beside: targetPaneID,
                                            axis: axis,
                                            insertBefore: insertBefore
                                        )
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
                .frame(width: geometry.size.width, height: geometry.size.height)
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

    private func minimalTabBar(isCompact: Bool) -> some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 68)

            WindowTitleBarDragArea()
                .frame(minWidth: 88, maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)

            HStack(spacing: 6) {
                Button {
                    showCommandPalette = true
                } label: {
                    Group {
                        if isCompact {
                            Image(systemName: "command")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "command")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.orange)
                                Text("命令面板")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, isCompact ? 6 : 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .accessibilityLabel("命令面板")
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
                    Group {
                        if isCompact {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                Text("更多")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, isCompact ? 6 : 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .accessibilityLabel("更多")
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
    @State private var sessionFilter = ""
    @State private var dropTargetTabID: UUID?

    private var filteredTabs: [TerminalTab] {
        let terms = sessionFilter
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !terms.isEmpty else { return workspace.tabs }

        return workspace.tabs.filter { tab in
            var searchableValues = [tab.displayTitle, tab.customTitle ?? ""]
            for session in tab.root.allSessions {
                searchableValues.append(contentsOf: [
                    session.title,
                    session.activeBastionProfile?.name,
                    session.activeBastionProfile?.host,
                    session.activeBastionProfile?.username,
                    session.blockStore.currentDirectory,
                    session.gitStatus?.branch,
                    session.blockStore.activeBlock?.command
                ].compactMap { $0 })
            }
            let searchableText = searchableValues.joined(separator: " ")
            return terms.allSatisfy { searchableText.localizedCaseInsensitiveContains($0) }
        }
    }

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
                        workspace.reopenRecentlyClosedTab()
                    } label: {
                        Label("重新打开已关闭会话", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!workspace.canReopenRecentlyClosedTab)

                    Divider()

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

            if workspace.tabs.count >= 3 || !sessionFilter.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("筛选会话、主机、目录…", text: $sessionFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            if let first = filteredTabs.first {
                                workspace.selectedTabID = first.id
                            }
                        }
                    if !sessionFilter.isEmpty {
                        Button {
                            sessionFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("清除筛选")
                    }
                    Text("\(filteredTabs.count)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 9)
                .padding(.top, 8)
            }

            ScrollView {
                LazyVStack(spacing: 4) {
                    if filteredTabs.isEmpty {
                        VStack(spacing: 7) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 19))
                                .foregroundStyle(.tertiary)
                            Text("没有匹配的会话")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Button("清除筛选") {
                                sessionFilter = ""
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 26)
                    } else {
                        ForEach(filteredTabs) { tab in
                            sessionRow(tab)
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 9)
            }

            Divider().opacity(0.5)
            HStack(spacing: 6) {
                Text("拖动排序 · 拖到窗格边缘分屏")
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
                    if tab.focusedSession.isGeneratingSessionTitle {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 10, height: 10)
                            .accessibilityLabel("AI 正在生成会话标题")
                            .transition(.scale.combined(with: .opacity))
                    }
                    Text(tab.displayTitle)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.28), value: tab.displayTitle)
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
                .animation(.easeInOut(duration: 0.2), value: tab.focusedSession.isGeneratingSessionTitle)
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
            if dropTargetTabID == tab.id {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.accentColor.opacity(0.8), lineWidth: 2)
                    .allowsHitTesting(false)
            } else if isSelected {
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
            Button {
                workspace.regenerateSessionTitle(for: tab.id)
            } label: {
                if tab.focusedSession.isGeneratingSessionTitle {
                    Label("正在生成会话标题…", systemImage: "hourglass")
                } else if let customTitle = tab.customTitle,
                          !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label("AI 生成并替换名称", systemImage: "sparkles")
                } else {
                    Label("AI 重新生成标题", systemImage: "sparkles")
                }
            }
            .disabled(tab.focusedSession.isGeneratingSessionTitle)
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
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { droppedIDs, location in
            guard let rawID = droppedIDs.first,
                  let draggedID = UUID(uuidString: rawID) else {
                return false
            }
            workspace.reorderTab(draggedID, relativeTo: tab.id, after: location.y > 17)
            dropTargetTabID = nil
            return true
        } isTargeted: { isTargeted in
            if isTargeted {
                dropTargetTabID = tab.id
            } else if dropTargetTabID == tab.id {
                dropTargetTabID = nil
            }
        }
        .help("拖动到列表可排序；拖到终端窗格可分屏")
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
    let onMoveTabIntoSplit: (UUID, UUID, SplitAxis, Bool) -> Bool
    let onSaveSnippet: (CommandBlock) -> Bool
    @State private var splitRatio: CGFloat = 0.5
    @State private var dragStartRatio: CGFloat?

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
                onMoveTabIntoSplit: onMoveTabIntoSplit,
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

        case .split(let id, let axis, let first, let second):
            GeometryReader { geometry in
                let isHorizontal = axis == .horizontal
                let dividerExtent: CGFloat = 12
                let availableExtent = max(
                    1,
                    (isHorizontal ? geometry.size.width : geometry.size.height) - dividerExtent
                )
                let minimumPaneExtent = min(180, availableExtent / 2)
                let firstExtent = min(
                    max(availableExtent * splitRatio, minimumPaneExtent),
                    availableExtent - minimumPaneExtent
                )

                Group {
                    if isHorizontal {
                        HStack(spacing: 0) {
                            splitChild(first)
                                .frame(width: firstExtent)
                                .frame(maxHeight: .infinity)
                            resizeHandle(axis: axis, availableExtent: availableExtent)
                            splitChild(second)
                                .frame(width: availableExtent - firstExtent)
                                .frame(maxHeight: .infinity)
                        }
                    } else {
                        VStack(spacing: 0) {
                            splitChild(first)
                                .frame(height: firstExtent)
                                .frame(maxWidth: .infinity)
                            resizeHandle(axis: axis, availableExtent: availableExtent)
                            splitChild(second)
                                .frame(height: availableExtent - firstExtent)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(id)
            }
        }
    }

    private func splitChild(_ child: SplitNode) -> some View {
        SplitNodeContainerView(
            node: child,
            focusedPaneID: focusedPaneID,
            paneCount: paneCount,
            isPaneZoomed: isPaneZoomed,
            onFocusPane: onFocusPane,
            onToggleZoom: onToggleZoom,
            onClosePane: onClosePane,
            onMoveTabIntoSplit: onMoveTabIntoSplit,
            onSaveSnippet: onSaveSnippet
        )
        .id(child.id)
    }

    private func resizeHandle(axis: SplitAxis, availableExtent: CGFloat) -> some View {
        SplitPaneResizeHandle(
            axis: axis,
            onDragChanged: { translation in
                if dragStartRatio == nil {
                    dragStartRatio = splitRatio
                }
                let baseRatio = dragStartRatio ?? splitRatio
                let ratioDelta = translation / availableExtent
                splitRatio = min(0.88, max(0.12, baseRatio + ratioDelta))
            },
            onDragEnded: {
                dragStartRatio = nil
            }
        )
    }
}

private struct SplitPaneResizeHandle: View {
    let axis: SplitAxis
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    @State private var isHovering = false

    var body: some View {
        let isHorizontal = axis == .horizontal
        ZStack {
            Rectangle()
                .fill(isHovering ? Color.accentColor.opacity(0.13) : Color.clear)
            Capsule()
                .fill(isHovering ? Color.accentColor : Color.secondary.opacity(0.5))
                .frame(width: isHorizontal ? 3 : 30, height: isHorizontal ? 30 : 3)
        }
        .frame(width: isHorizontal ? 12 : nil, height: isHorizontal ? nil : 12)
        .frame(maxWidth: isHorizontal ? nil : .infinity, maxHeight: isHorizontal ? .infinity : nil)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    onDragChanged(isHorizontal ? value.translation.width : value.translation.height)
                }
                .onEnded { _ in onDragEnded() }
        )
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                (isHorizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .help(isHorizontal ? "拖动调整左右窗格宽度" : "拖动调整上下窗格高度")
        .accessibilityLabel(isHorizontal ? "调整左右分屏宽度" : "调整上下分屏高度")
        .animation(.easeOut(duration: 0.12), value: isHovering)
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
    let onMoveTabIntoSplit: (UUID, UUID, SplitAxis, Bool) -> Bool
    let onSaveSnippet: (CommandBlock) -> Bool
    @State private var isSessionSplitDropTargeted = false

    var body: some View {
        GeometryReader { geometry in
        VStack(spacing: 0) {
            if paneCount > 1 {
                paneMiniHeader
                Divider().opacity(0.14)
            }

            ZStack(alignment: .topTrailing) {
            // Raw PTY canvas (automatically active for SSH / JumpServer / password / TUI / Classic mode)
            if session.shouldShowRawTerminal {
                Group {
                    if shouldShowRawAIPanel {
                        if geometry.size.width >= 640 {
                            HSplitView {
                                rawTerminalContent
                                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                                rawAIConversationPanel
                                    .frame(minWidth: 280, idealWidth: 350, maxWidth: 480, maxHeight: .infinity)
                            }
                        } else {
                            ZStack(alignment: .topTrailing) {
                                rawTerminalContent

                                rawAIConversationPanel
                                    .frame(
                                        width: min(460, max(0, geometry.size.width - 20)),
                                        height: min(520, max(0, geometry.size.height * 0.56))
                                    )
                                    .padding(10)
                            }
                        }
                    } else {
                        rawTerminalContent
                    }
                }
                .transition(.opacity)
            }

            if session.shouldShowUnifiedTimeline {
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
                .transition(.opacity)
            }

            if session.isSearchBarOpen {
                TerminalSearchBar(session: session)
                    .padding(12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        }
        .animation(.easeInOut(duration: 0.18), value: session.shouldShowUnifiedTimeline)
        .animation(.easeInOut(duration: 0.18), value: shouldShowRawAIPanel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Keep the remote PTY alive while the AI conversation is visible beside it.
            session.startIfNeeded()
        }
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { droppedIDs, location in
            guard let rawID = droppedIDs.first,
                  let sourceTabID = UUID(uuidString: rawID) else {
                return false
            }

            let width = max(1, geometry.size.width)
            let height = max(1, geometry.size.height)
            let horizontalEdgeDistance = min(location.x, width - location.x) / width
            let verticalEdgeDistance = min(location.y, height - location.y) / height

            if horizontalEdgeDistance <= verticalEdgeDistance {
                return onMoveTabIntoSplit(
                    sourceTabID,
                    session.id,
                    .horizontal,
                    location.x < width / 2
                )
            }
            return onMoveTabIntoSplit(
                sourceTabID,
                session.id,
                .vertical,
                location.y < height / 2
            )
        } isTargeted: { isTargeted in
            isSessionSplitDropTargeted = isTargeted
        }
        .overlay {
            if isSessionSplitDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.09))
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
                    VStack(spacing: 5) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 19, weight: .medium))
                        Text("放开会话以分屏")
                            .font(.system(size: 12, weight: .semibold))
                        Text("靠近左右或上下边缘决定方向")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(6)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isSessionSplitDropTargeted)
        }
    }

    private var shouldShowRawAIPanel: Bool {
        session.isRawCommandOverlayOpen
            && !session.blockStore.isAlternateScreenActive
            && session.detectedBastionPrompt == nil
    }

    private var rawTerminalContent: some View {
        VStack(spacing: 0) {
            if let promptBannerKind = session.detectedBastionPrompt {
                BastionSmartBanner(session: session, kind: promptBannerKind)
            }

            rawTerminalCanvas

        }
    }

    private var rawAIConversationPanel: some View {
        RawScreenAIPanel(session: session, showsInput: true)
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(Color.accentColor.opacity(0.42), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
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
    let showsInput: Bool
    @FocusState private var isPromptFocused: Bool
    @State private var copiedConversationRecently = false
    @State private var expandedAgentResultIDs: Set<UUID> = []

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
                Text("AI 对话")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(themeAccent)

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
                            if !session.archivedRawConversations.isEmpty {
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: 8) {
                                        ForEach(session.archivedRawConversations) { conversation in
                                            VStack(alignment: .leading, spacing: 4) {
                                                HStack(spacing: 7) {
                                                    Image(systemName: "clock.arrow.circlepath")
                                                        .font(.system(size: 9.5, weight: .semibold))
                                                        .foregroundStyle(themeAccent)
                                                    Text(conversation.title)
                                                        .font(.system(size: 11, weight: .medium))
                                                        .lineLimit(1)
                                                        .foregroundStyle(themeForeground)
                                                    Spacer(minLength: 4)
                                                    Text(Self.archivedConversationTimeLabel(conversation.endedAt))
                                                        .font(.system(size: 9.5, design: .monospaced))
                                                        .foregroundStyle(themeMutedForeground)
                                                }

                                                Text(conversation.turns
                                                    .last(where: { $0.role == "assistant" })?.text ?? "")
                                                    .font(.system(size: 11))
                                                    .lineLimit(2)
                                                    .foregroundStyle(themeMutedForeground)
                                                    .fixedSize(horizontal: false, vertical: true)

                                                Button("恢复查看") {
                                                    session.rawConversation = conversation.turns
                                                    session.isRawCommandOverlayOpen = true
                                                }
                                                .font(.system(size: 10, weight: .medium))
                                                .buttonStyle(.plain)
                                                .foregroundStyle(themeAccent)
                                                .padding(.top, 1)
                                            }
                                            .padding(9)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(themeBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .stroke(themeForeground.opacity(0.10), lineWidth: 0.8)
                                            )
                                        }
                                    }
                                } label: {
                                    Label(
                                        "历史 AI 会话 (\(session.archivedRawConversations.count))",
                                        systemImage: "archivebox"
                                    )
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(themeMutedForeground)
                                }
                                .padding(9)
                                .background(themeBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(themeForeground.opacity(0.10), lineWidth: 0.8)
                                )
                            }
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
                                } else if turn.role == "tool" {
                                    agentExecutionResultCard(turn.text)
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
                                                AIConversationResponseView(
                                                    text: replyTextOmittingSuggestedCommand(replyText, command: cmd),
                                                    isStreaming: session.isGeneratingRawAI,
                                                    foreground: themeForeground,
                                                    mutedForeground: themeMutedForeground,
                                                    accent: themeAccent,
                                                    codeSurface: commandSurface,
                                                    onCopy: copyToPasteboard,
                                                    onRun: runRawAICommand
                                                )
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
                                                            if cmd.count > 120 {
                                                                Text("横向滚动查看完整命令")
                                                                    .font(.system(size: 9.5))
                                                                    .foregroundStyle(themeMutedForeground)
                                                            }
                                                        }
                                                        .foregroundStyle(themeMutedForeground)

                                                        ScrollView([.horizontal, .vertical]) {
                                                            Text(cmd)
                                                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                                .foregroundStyle(activeTheme.isDark ? Color.green : Color(red: 0.06, green: 0.43, blue: 0.20))
                                                                .textSelection(.enabled)
                                                                .fixedSize(horizontal: true, vertical: true)
                                                                .padding(.horizontal, 8)
                                                                .padding(.vertical, 7)
                                                        }
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                        .frame(height: suggestedCommandPreviewHeight(cmd))
                                                        .background(
                                                            (activeTheme.isDark ? Color.black : Color.white).opacity(0.34),
                                                            in: RoundedRectangle(cornerRadius: 6)
                                                        )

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
                                                                if let approved = approvedAICommandIfNeeded(cmd) {
                                                                    session.typeRawGeneratedCommand(command: approved.command, execute: true)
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
            } else if showsInput && session.rawAIPromptText.isEmpty && !session.isGeneratingRawAI && session.rawAIError == nil {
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

            if showsInput {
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

            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(themeAccent)
                Text("模型")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(themeMutedForeground)

                Menu {
                    Section("选择模型") {
                        ForEach(session.settings.selectableModelIDs, id: \.self) { modelID in
                            Button {
                                session.settings.modelName = modelID
                            } label: {
                                if session.settings.modelName == modelID {
                                    Label(modelID, systemImage: "checkmark")
                                } else {
                                    Text(modelID)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(session.settings.modelName)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(themeForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(themeBackground, in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("切换远程 AI 助手使用的模型")

                Toggle("自动操作", isOn: Binding(
                    get: { session.settings.autoOperateInAgent },
                    set: { session.settings.autoOperateInAgent = $0 }
                ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 10.5, weight: .medium))
                    .help("仅在当前消息明确要求操作时自动执行，最多 12 步；普通提问只自动运行白名单只读命令，删除、清理、截断、写文件和服务重启均需你确认。")

                Spacer(minLength: 0)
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
            if showsInput { isPromptFocused = true }
        }
        .onKeyPress(.escape) {
            session.isRawCommandOverlayOpen = false
            return .handled
        }
    }

    private func color(from rgba: TerminalColor.RGBA) -> Color {
        Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    private static func archivedConversationTimeLabel(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    @ViewBuilder
    private func agentExecutionResultCard(_ text: String) -> some View {
        if let result = RawAgentExecutionResult.parse(text) {
            RawAgentExecutionResultCard(
                result: result,
                foreground: themeForeground,
                mutedForeground: themeMutedForeground,
                background: themeBackground,
                surface: commandSurface,
                onCopy: copyToPasteboard
            )
        } else {
            Text(markdownReply(text))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(themeForeground)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(commandSurface, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func replyTextOmittingSuggestedCommand(_ text: String, command: String?) -> String {
        guard let command, command.count >= 120,
              let commandRange = text.range(of: command) else {
            return text
        }

        let replacement = "完整命令已放在下方的「建议命令」区域。"
        let prefixRange = text.startIndex..<commandRange.lowerBound
        if let openingFence = text.range(of: "```", options: .backwards, range: prefixRange),
           let closingFence = text.range(of: "```", range: commandRange.upperBound..<text.endIndex) {
            return text.replacingCharacters(in: openingFence.lowerBound..<closingFence.upperBound, with: "\n\(replacement)\n")
        }
        return text.replacingOccurrences(of: command, with: replacement)
    }

    private func suggestedCommandPreviewHeight(_ command: String) -> CGFloat {
        let lineCount = command.reduce(into: 1) { count, character in
            if character.isNewline { count += 1 }
        }
        return min(112, max(36, CGFloat(lineCount) * 17 + 14))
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
        ClipboardText.write(text)
    }

    private func runRawAICommand(_ command: String) {
        guard let approved = approvedAICommandIfNeeded(command) else { return }
        session.typeRawGeneratedCommand(command: approved.command, execute: true)
        RuntimeLog.info("ai.command.card_dispatched", fields: [
            "command_length": String(approved.command.count)
        ])
    }

    private func markdownReply(_ text: String) -> AttributedString {
        guard !session.isGeneratingRawAI else { return AttributedString(text) }
        let readableText = AIReplyMarkdownFormatter.format(text)
        return (try? AttributedString(markdown: readableText)) ?? AttributedString(readableText)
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

private struct AIConversationResponseSegment: Identifiable {
    enum Kind {
        case paragraph
        case command
        case code
    }

    let id: Int
    let kind: Kind
    let text: String
    let language: String
}

private enum AIConversationResponseFormatter {
    private static let shellCommands: Set<String> = [
        "apt", "awk", "bash", "brew", "cat", "chmod", "chown", "command", "cp", "curl", "cut",
        "df", "diff", "dirname", "dmesg", "docker", "du", "echo", "env", "export", "fd", "find",
        "free", "git", "grep", "head", "helm", "hostname", "id", "ip", "journalctl", "jq", "kill",
        "kubectl", "launchctl", "less", "ln", "ls", "lsblk", "lsof", "make", "mkdir", "mount",
        "mv", "nc", "netstat", "nice", "nohup", "npm", "npx", "op", "openssl", "passwd", "pgrep",
        "pip", "podman", "printf", "ps", "pwd", "python", "python3", "readlink", "rg", "rm", "rmdir",
        "rpm", "rsync", "ruby", "scp", "sed", "sh", "sleep", "sort", "sftp", "ss", "ssh", "stat",
        "sudo", "systemctl", "tail", "tar", "tee", "test", "timeout", "top", "touch", "uname", "uptime",
        "vim", "wc", "wget", "which", "whoami", "xargs", "yarn", "zsh"
    ]

    static func segments(in source: String) -> [AIConversationResponseSegment] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var result: [AIConversationResponseSegment] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var codeLanguage = ""
        var inFence = false

        func append(_ kind: AIConversationResponseSegment.Kind, _ value: String, language: String = "") {
            let text = value.trimmingCharacters(in: .newlines)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            result.append(AIConversationResponseSegment(
                id: result.count,
                kind: kind,
                text: text,
                language: language
            ))
        }

        func flushProse() {
            guard !proseLines.isEmpty else { return }
            append(.paragraph, proseLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines))
            proseLines.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inFence {
                    let code = codeLines.joined(separator: "\n")
                    let isShell = isShellLanguage(codeLanguage) || (codeLanguage.isEmpty && looksLikeShellCommand(code))
                    append(isShell ? .command : .code, code, language: codeLanguage)
                    codeLines.removeAll(keepingCapacity: true)
                    codeLanguage = ""
                    inFence = false
                } else {
                    flushProse()
                    codeLanguage = String(trimmed.dropFirst(3))
                        .split(whereSeparator: \.isWhitespace)
                        .first.map(String.init)?.lowercased() ?? ""
                    inFence = true
                }
                index += 1
                continue
            }

            if inFence {
                codeLines.append(line)
                index += 1
                continue
            }

            guard !trimmed.isEmpty else {
                flushProse()
                index += 1
                continue
            }

            if isMarkdownStructure(trimmed) {
                flushProse()
                if isListItem(trimmed) {
                    var listLines = [trimmed]
                    var next = index + 1
                    while next < lines.count {
                        let item = lines[next].trimmingCharacters(in: .whitespaces)
                        guard isListItem(item) else { break }
                        listLines.append(item)
                        next += 1
                    }
                    append(.paragraph, listLines.joined(separator: "\n"))
                    index = next
                } else {
                    append(.paragraph, trimmed)
                    index += 1
                }
                continue
            }

            let commandLine = shellCommandLine(trimmed)
            if let commandLine {
                flushProse()
                var commandLines = [commandLine]
                var next = index + 1
                if let terminator = heredocTerminator(in: commandLine) {
                    while next < lines.count {
                        let heredocLine = lines[next]
                        commandLines.append(heredocLine)
                        next += 1
                        if heredocLine.trimmingCharacters(in: .whitespaces) == terminator { break }
                    }
                }
                append(.command, commandLines.joined(separator: "\n"), language: "sh")
                index = next
                continue
            }

            if let (description, command) = splitTrailingCommand(in: trimmed) {
                if !description.isEmpty { proseLines.append(description) }
                flushProse()
                append(.command, command, language: "sh")
                index += 1
                continue
            }

            proseLines.append(trimmed)
            index += 1
        }

        if inFence {
            let code = codeLines.joined(separator: "\n")
            let isShell = isShellLanguage(codeLanguage) || (codeLanguage.isEmpty && looksLikeShellCommand(code))
            append(isShell ? .command : .code, code, language: codeLanguage)
        }
        flushProse()
        return result
    }

    private static func shellCommandLine(_ line: String) -> String? {
        var candidate = line.trimmingCharacters(in: .whitespaces)
        if candidate.hasPrefix("$ ") { candidate = String(candidate.dropFirst(2)) }
        if candidate.hasPrefix("❯ ") { candidate = String(candidate.dropFirst(2)) }
        if candidate.first == "`", candidate.last == "`", candidate.count > 1 {
            candidate = String(candidate.dropFirst().dropLast())
        }
        guard looksLikeShellCommand(candidate) else { return nil }
        return candidate
    }

    private static func looksLikeShellCommand(_ text: String) -> Bool {
        guard let firstLine = text.components(separatedBy: .newlines).first else { return false }
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix(">") else { return false }
        guard let token = trimmed.split(whereSeparator: \.isWhitespace).first else { return false }
        let executable = token.split(separator: "/").last.map(String.init) ?? String(token)
        return shellCommands.contains(executable.lowercased())
    }

    private static func splitTrailingCommand(in line: String) -> (String, String)? {
        let separator = line.range(of: "：", options: .backwards) ?? line.range(of: ":", options: .backwards)
        guard let separator else { return nil }
        let description = String(line[..<separator.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        var command = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        command = command.trimmingCharacters(in: CharacterSet(charactersIn: "`。，；"))
        guard looksLikeShellCommand(command) else { return nil }
        return (description, command)
    }

    private static func heredocTerminator(in command: String) -> String? {
        guard let marker = command.range(of: "<<") else { return nil }
        var remainder = command[marker.upperBound...].trimmingCharacters(in: .whitespaces)
        if remainder.hasPrefix("-") { remainder = String(remainder.dropFirst().drop(while: \.isWhitespace)) }
        guard let word = remainder.split(whereSeparator: \.isWhitespace).first else { return nil }
        let terminator = word.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`"))
        return terminator.isEmpty ? nil : terminator
    }

    private static func isShellLanguage(_ language: String) -> Bool {
        ["sh", "shell", "bash", "zsh", "fish", "console", "terminal"].contains(language)
    }

    private static func isMarkdownStructure(_ line: String) -> Bool {
        line.hasPrefix("#") || line.hasPrefix("> ") || isListItem(line)
    }

    private static func isListItem(_ line: String) -> Bool {
        ["- ", "* ", "+ ", "• ", "1) ", "2) ", "3) ", "4) ", "5) ", "6) ", "7) ", "8) ", "9) "]
            .contains(where: line.hasPrefix)
            || (line.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil)
    }
}

private struct AIConversationResponseView: View {
    let text: String
    let isStreaming: Bool
    let foreground: Color
    let mutedForeground: Color
    let accent: Color
    let codeSurface: Color
    let onCopy: (String) -> Void
    let onRun: (String) -> Void

    @State private var copiedSegmentID: Int?

    var body: some View {
        Group {
            if isStreaming {
                Text(text)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(AIConversationResponseFormatter.segments(in: text)) { segment in
                        switch segment.kind {
                        case .paragraph:
                            let markdown = (try? AttributedString(markdown: segment.text)) ?? AttributedString(segment.text)
                            Text(markdown)
                                .lineSpacing(5)
                                .foregroundStyle(foreground)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .command, .code:
                            codeCard(segment)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func codeCard(_ segment: AIConversationResponseSegment) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: segment.kind == .command ? "terminal.fill" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(segment.kind == .command ? Color.green : accent)
                Text(segment.kind == .command ? "命令" : (segment.language.isEmpty ? "代码" : segment.language.uppercased()))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(mutedForeground)
                Spacer(minLength: 8)
                if segment.kind == .command {
                    Button {
                        onRun(segment.text)
                    } label: {
                        Label("执行", systemImage: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.green)
                    .help("直接执行这条命令")
                }

                Button {
                    onCopy(segment.text)
                    copiedSegmentID = segment.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedSegmentID == segment.id { copiedSegmentID = nil }
                    }
                } label: {
                    Label(copiedSegmentID == segment.id ? "已复制" : "复制", systemImage: copiedSegmentID == segment.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(copiedSegmentID == segment.id ? Color.green : accent)
                .help(segment.kind == .command ? "复制这条命令" : "复制这段代码")
            }

            ScrollView([.horizontal, .vertical]) {
                Text(segment.text)
                    .font(.system(size: 12.3, weight: .medium, design: .monospaced))
                    .foregroundStyle(segment.kind == .command ? Color.green : foreground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: codePreviewHeight(segment.text))
            .background(codeSurface.opacity(0.9), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(codeSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(foreground.opacity(0.10), lineWidth: 0.8))
    }

    private func codePreviewHeight(_ code: String) -> CGFloat {
        let lineCount = max(1, code.components(separatedBy: .newlines).count)
        return min(260, max(34, CGFloat(lineCount) * 17 + 14))
    }
}

private struct RawAgentExecutionResult: Equatable {
    let command: String
    let status: String
    let exitCode: String
    let output: String

    static func parse(_ text: String) -> RawAgentExecutionResult? {
        let lines = text.components(separatedBy: "\n")
        guard let firstLine = lines.first, firstLine.hasPrefix("命令："),
              let statusIndex = lines.firstIndex(where: { $0.hasPrefix("结果状态：") }),
              let exitCodeIndex = lines.firstIndex(where: { $0.hasPrefix("退出码：") }),
              let outputIndex = lines.firstIndex(of: "终端输出："),
              statusIndex > 0, exitCodeIndex == statusIndex + 1, outputIndex == exitCodeIndex + 1 else {
            return nil
        }

        let commandLines = [String(firstLine.dropFirst("命令：".count))] + Array(lines[1..<statusIndex])
        var outputLines = Array(lines.dropFirst(outputIndex + 1))
        if outputLines.last == "请依据输出继续完成用户目标，不要重复执行这条命令。" {
            outputLines.removeLast()
        }

        let command = commandLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }

        return RawAgentExecutionResult(
            command: command,
            status: String(lines[statusIndex].dropFirst("结果状态：".count)),
            exitCode: String(lines[exitCodeIndex].dropFirst("退出码：".count)),
            output: outputLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

private struct RawAgentExecutionResultCard: View {
    let result: RawAgentExecutionResult
    let foreground: Color
    let mutedForeground: Color
    let background: Color
    let surface: Color
    let onCopy: (String) -> Void

    @State private var isExpanded = false

    private var outputLineCount: Int {
        result.output.isEmpty ? 0 : outputLines.count
    }

    private var outputLines: [String] {
        result.output.components(separatedBy: .newlines)
    }

    private var canExpandOutput: Bool {
        result.output.count > 360 || outputLineCount > 7
    }

    private var visibleOutputLines: ArraySlice<String> {
        guard canExpandOutput, !isExpanded else { return outputLines[...] }
        return outputLines.prefix(7)
    }

    private var statusColor: Color {
        result.status == "已返回" ? .green : .orange
    }

    private var exitCodeColor: Color {
        switch result.exitCode {
        case "0": .green
        case "未知": mutedForeground
        default: .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
                Text("命令执行")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(foreground)
                Spacer(minLength: 4)
                Text(result.status)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(statusColor.opacity(0.12), in: Capsule())
                Text(result.exitCode == "未知" ? "退出未知" : "退出 \(result.exitCode)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(exitCodeColor)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label("执行命令", systemImage: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(mutedForeground)
                    Spacer()
                    Button {
                        onCopy(result.command)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(mutedForeground)
                    .help("复制命令")
                }

                ScrollView(.horizontal) {
                    Text(result.command)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                }
                .background(background, in: RoundedRectangle(cornerRadius: 7))
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Label("终端输出", systemImage: "text.alignleft")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(mutedForeground)
                    Text("\(outputLineCount) 行")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(mutedForeground.opacity(0.85))
                    Spacer()
                    if !result.output.isEmpty {
                        Button {
                            onCopy(result.output)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(mutedForeground)
                        .help("复制终端输出")
                    }
                    if canExpandOutput {
                        Button(isExpanded ? "收起" : "展开") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isExpanded.toggle()
                            }
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                    }
                }

                ScrollView([.horizontal, .vertical]) {
                    if result.output.isEmpty {
                        Text("终端未返回文本输出")
                            .font(.system(size: 10.5))
                            .foregroundStyle(mutedForeground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(visibleOutputLines.enumerated()), id: \.offset) { row in
                                HStack(spacing: 8) {
                                    Text(String(row.offset + 1))
                                        .font(.system(size: 9, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(mutedForeground.opacity(0.7))
                                        .frame(width: 22, alignment: .trailing)
                                    Text(row.element.isEmpty ? " " : row.element)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(foreground)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    row.offset.isMultiple(of: 2) ? foreground.opacity(0.035) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                            }
                        }
                        .padding(5)
                    }
                }
                .frame(maxHeight: isExpanded ? 230 : 128)
                .background(background, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(foreground.opacity(0.10), lineWidth: 0.8)
        )
    }
}

private enum AIReplyMarkdownFormatter {
    static func format(_ text: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var blocks: [String] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var isInsideCodeFence = false

        func flushProse() {
            guard !proseLines.isEmpty else { return }
            let paragraph = proseLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append(contentsOf: sentenceParagraphs(paragraph))
            proseLines.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if isInsideCodeFence {
                    codeLines.append(line)
                    blocks.append(codeLines.joined(separator: "\n"))
                    codeLines.removeAll(keepingCapacity: true)
                    isInsideCodeFence = false
                } else {
                    flushProse()
                    codeLines = [line]
                    isInsideCodeFence = true
                }
                index += 1
                continue
            }

            if isInsideCodeFence {
                codeLines.append(line)
                index += 1
                continue
            }

            if trimmed.isEmpty {
                flushProse()
                index += 1
                continue
            }

            if trimmed.contains("|"), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                flushProse()
                let headers = tableCells(trimmed)
                index += 2
                var rows: [String] = []

                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.contains("|"), !row.isEmpty else { break }
                    let cells = tableCells(row)
                    let fields = zip(headers, cells).filter { !$0.0.isEmpty && !$0.1.isEmpty }
                    if let title = fields.first {
                        let details = fields.dropFirst().map { "- **\($0.0):** \($0.1)" }
                        rows.append((["**\(title.0): \(title.1)**"] + details).joined(separator: "\n\n"))
                    }
                    index += 1
                }

                if !rows.isEmpty {
                    blocks.append(rows.joined(separator: "\n\n"))
                }
                continue
            }

            if isStructuralLine(trimmed) {
                flushProse()
                blocks.append(trimmed)
            } else {
                proseLines.append(trimmed)
            }
            index += 1
        }

        if isInsideCodeFence {
            blocks.append(codeLines.joined(separator: "\n"))
        }
        flushProse()
        return blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func tableCells(_ line: String) -> [String] {
        line.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let cells = tableCells(line)
        return !cells.isEmpty && cells.allSatisfy { cell in
            cell.count >= 3 && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func isStructuralLine(_ line: String) -> Bool {
        if line.hasPrefix("#") || line.hasPrefix("> ") || line == "---" { return true }
        if ["- ", "* ", "+ ", "• ", "1) ", "2) ", "3) ", "4) ", "5) ", "6) ", "7) ", "8) ", "9) "]
            .contains(where: line.hasPrefix) { return true }

        guard let firstToken = line.split(whereSeparator: \.isWhitespace).first,
              firstToken.hasSuffix("."), firstToken.dropLast().allSatisfy(\.isNumber) else {
            return false
        }
        return true
    }

    private static func sentenceParagraphs(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if "。！？".contains(character) {
                sentences.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty { sentences.append(remainder) }
        guard sentences.count > 2 else { return [text] }

        return stride(from: 0, to: sentences.count, by: 2).map { start in
            sentences[start..<min(start + 2, sentences.count)].joined(separator: " ")
        }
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
                    Toggle("明确操作请求时自动执行（每轮最多 12 步）", isOn: $settings.autoOperateInAgent)
                    Toggle("未开启自动操作时运行安全只读命令", isOn: $settings.autoRunSafeReadOnlyInAgent)
                    Text("普通提问和只读排查不会触发修改命令。明确提出操作目标后，Agent 才会自动执行非只读步骤；删除、清理、截断、写文件、sudo、服务操作、交互式程序和新的远程连接会暂停给你审核。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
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
