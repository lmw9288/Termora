import AppKit
import Foundation
import NeuralTermCore
import Observation

public enum SplitAxis: String, Codable, Sendable {
    case horizontal = "horizontal" // side-by-side (left | right)
    case vertical = "vertical"     // stacked (top / bottom)
}

private indirect enum PersistedSplitNode: Codable {
    case leaf(cwd: String, isClassicRaw: Bool, bastionProfileID: UUID?)
    case split(axis: SplitAxis, first: PersistedSplitNode, second: PersistedSplitNode)
}

private struct PersistedTab: Codable {
    let customTitle: String?
    let root: PersistedSplitNode
}

private struct PersistedWorkspace: Codable {
    let tabs: [PersistedTab]
    let selectedTabIndex: Int
}

indirect enum WorkspaceLaunchNode: Codable, Equatable {
    case leaf(cwd: String, isClassicRaw: Bool, bastionProfileID: UUID?)
    case split(axis: SplitAxis, first: WorkspaceLaunchNode, second: WorkspaceLaunchNode)

    var paneCount: Int {
        switch self {
        case .leaf:
            return 1
        case .split(_, let first, let second):
            return first.paneCount + second.paneCount
        }
    }

    var bastionProfileIDs: [UUID] {
        switch self {
        case .leaf(_, _, let profileID):
            return profileID.map { [$0] } ?? []
        case .split(_, let first, let second):
            return first.bastionProfileIDs + second.bastionProfileIDs
        }
    }
}

struct WorkspaceLaunchPreset: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var createdAt: Date
    var root: WorkspaceLaunchNode

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), root: WorkspaceLaunchNode) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.root = root
    }
}

indirect enum SplitNode: Identifiable {
    case leaf(TerminalSessionController)
    case split(id: UUID, axis: SplitAxis, first: SplitNode, second: SplitNode)

    var id: UUID {
        switch self {
        case .leaf(let session): return session.id
        case .split(let id, _, _, _): return id
        }
    }

    var allSessions: [TerminalSessionController] {
        switch self {
        case .leaf(let session):
            return [session]
        case .split(_, _, let first, let second):
            return first.allSessions + second.allSessions
        }
    }

    func session(withID targetID: UUID) -> TerminalSessionController? {
        switch self {
        case .leaf(let session):
            return session.id == targetID ? session : nil
        case .split(_, _, let first, let second):
            return first.session(withID: targetID) ?? second.session(withID: targetID)
        }
    }

    func splitting(targetID: UUID, axis: SplitAxis, newSession: TerminalSessionController) -> SplitNode {
        switch self {
        case .leaf(let session):
            if session.id == targetID {
                return .split(id: UUID(), axis: axis, first: .leaf(session), second: .leaf(newSession))
            }
            return self
        case .split(let id, let existingAxis, let first, let second):
            return .split(
                id: id,
                axis: existingAxis,
                first: first.splitting(targetID: targetID, axis: axis, newSession: newSession),
                second: second.splitting(targetID: targetID, axis: axis, newSession: newSession)
            )
        }
    }

    func removing(targetID: UUID) -> SplitNode? {
        switch self {
        case .leaf(let session):
            return session.id == targetID ? nil : self
        case .split(let id, let axis, let first, let second):
            let newFirst = first.removing(targetID: targetID)
            let newSecond = second.removing(targetID: targetID)
            switch (newFirst, newSecond) {
            case (nil, nil): return nil
            case (let remaining?, nil): return remaining
            case (nil, let remaining?): return remaining
            case (let f?, let s?): return .split(id: id, axis: axis, first: f, second: s)
            }
        }
    }
}

@MainActor
@Observable
final class TerminalTab: Identifiable {
    let id = UUID()
    var root: SplitNode
    var focusedPaneID: UUID
    var customTitle: String?
    var isPaneZoomed: Bool = false
    var isBroadcastInput: Bool = false

    init(initialSession: TerminalSessionController) {
        self.root = .leaf(initialSession)
        self.focusedPaneID = initialSession.id
    }

    init(root: SplitNode, customTitle: String?) {
        self.root = root
        self.focusedPaneID = root.allSessions.first!.id
        self.customTitle = customTitle
    }

    var focusedSession: TerminalSessionController {
        root.session(withID: focusedPaneID) ?? root.allSessions.first!
    }

    var displayTitle: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let session = focusedSession
        if let bastion = session.activeBastionProfile {
            return bastion.name.isEmpty ? bastion.host : bastion.name
        }
        if let active = session.blockStore.activeBlock, active.isRunning, !active.command.isEmpty {
            return active.command
        }
        let dir = session.blockStore.currentDirectory
        if dir == NSHomeDirectory() { return "~" }
        let last = (dir as NSString).lastPathComponent
        return last.isEmpty ? dir : last
    }
}

@MainActor
@Observable
final class WorkspaceStore {
    private static let layoutStorageKey = "NeuralTerm.WorkspaceLayout.v1"
    private static let launchPresetsStorageKey = "Termora.WorkspaceLaunchPresets.v1"

    let aiSettings = AISettingsModel()
    let bastionStore = BastionStore()
    let snippetStore = SnippetStore()
    var tabs: [TerminalTab] = []
    var launchPresets: [WorkspaceLaunchPreset] = [] {
        didSet { saveLaunchPresets() }
    }
    var selectedTabID: UUID {
        didSet {
            for session in activeTab.root.allSessions {
                session.hasUnreadCompletion = false
                session.unreadCompletionFailed = false
            }
            saveLayout()
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.launchPresetsStorageKey),
           let decoded = try? JSONDecoder().decode([WorkspaceLaunchPreset].self, from: data) {
            self.launchPresets = decoded
        }

        if let restored = Self.loadPersistedWorkspace(), !restored.tabs.isEmpty {
            var loadedTabs: [TerminalTab] = []
            for savedTab in restored.tabs {
                let node = Self.buildSplitNode(from: savedTab.root, settings: aiSettings, bastionStore: bastionStore)
                loadedTabs.append(TerminalTab(root: node, customTitle: savedTab.customTitle))
            }
            self.tabs = loadedTabs
            let clampedIdx = min(max(0, restored.selectedTabIndex), loadedTabs.count - 1)
            self.selectedTabID = loadedTabs[clampedIdx].id
        } else {
            let firstSession = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore)
            let firstTab = TerminalTab(initialSession: firstSession)
            self.tabs = [firstTab]
            self.selectedTabID = firstTab.id
        }

        for tab in tabs {
            refreshBroadcastHandlers(for: tab)
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.saveLayout()
            }
        }
    }

    var activeTab: TerminalTab {
        tabs.first(where: { $0.id == selectedTabID }) ?? tabs[0]
    }

    var activeSession: TerminalSessionController {
        activeTab.focusedSession
    }

    func focusSession(_ sessionID: UUID) {
        guard let tab = tabs.first(where: { $0.root.session(withID: sessionID) != nil }) else { return }
        tab.focusedPaneID = sessionID
        if selectedTabID != tab.id {
            selectedTabID = tab.id
        } else {
            saveLayout()
        }
    }

    func newTab() {
        let cwd = activeSession.blockStore.currentDirectory
        let session = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore, initialDirectory: cwd)
        let tab = TerminalTab(initialSession: session)
        refreshBroadcastHandlers(for: tab)
        tabs.append(tab)
        selectedTabID = tab.id
        saveLayout()
    }

    func duplicateTab(_ id: UUID) {
        guard let target = tabs.first(where: { $0.id == id }) else { return }
        let cwd = target.focusedSession.blockStore.currentDirectory
        let session = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore, initialDirectory: cwd)
        let copy = TerminalTab(initialSession: session)
        refreshBroadcastHandlers(for: copy)
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs.insert(copy, at: idx + 1)
        } else {
            tabs.append(copy)
        }
        selectedTabID = copy.id
        saveLayout()
    }

    func closeOtherTabs(except keepID: UUID) {
        guard tabs.count > 1 else { return }
        for tab in tabs where tab.id != keepID {
            for s in tab.root.allSessions {
                s.shutdown()
            }
        }
        tabs.removeAll { $0.id != keepID }
        if let kept = tabs.first {
            selectedTabID = kept.id
        }
        saveLayout()
    }

    func connectBastion(_ profile: BastionProfile) {
        RuntimeLog.info("bastion.connect.requested")
        let session = TerminalSessionController(
            settings: aiSettings,
            bastionStore: bastionStore,
            bastionProfile: profile
        )
        let tab = TerminalTab(initialSession: session)
        refreshBroadcastHandlers(for: tab)
        tabs.append(tab)
        selectedTabID = tab.id
        saveLayout()
    }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        for s in tabs[idx].root.allSessions {
            s.shutdown()
        }
        tabs.remove(at: idx)
        if tabs.isEmpty {
            let fresh = TerminalTab(initialSession: TerminalSessionController(settings: aiSettings, bastionStore: bastionStore))
            refreshBroadcastHandlers(for: fresh)
            tabs = [fresh]
            selectedTabID = fresh.id
        } else if selectedTabID == id {
            selectedTabID = tabs[min(idx, tabs.count - 1)].id
        }
        saveLayout()
    }

    func splitActivePane(axis: SplitAxis) {
        let tab = activeTab
        tab.isPaneZoomed = false
        let cwd = tab.focusedSession.blockStore.currentDirectory
        let newSession = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore, initialDirectory: cwd)
        tab.root = tab.root.splitting(targetID: tab.focusedPaneID, axis: axis, newSession: newSession)
        tab.focusedPaneID = newSession.id
        refreshBroadcastHandlers(for: tab)
        saveLayout()
    }

    @discardableResult
    func saveActiveTabAsLaunchPreset(name: String) -> WorkspaceLaunchPreset? {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty else { return nil }

        let preset = WorkspaceLaunchPreset(
            name: cleanedName,
            root: Self.makeLaunchNode(from: activeTab.root)
        )
        launchPresets.removeAll { $0.name.localizedCaseInsensitiveCompare(cleanedName) == .orderedSame }
        launchPresets.insert(preset, at: 0)
        RuntimeLog.info("workspace.preset.saved", fields: [
            "pane_count": String(preset.root.paneCount),
            "remote_pane_count": String(preset.root.bastionProfileIDs.count)
        ])
        return preset
    }

    func deleteLaunchPreset(_ id: UUID) {
        launchPresets.removeAll { $0.id == id }
    }

    func canLaunch(_ preset: WorkspaceLaunchPreset) -> Bool {
        let availableProfileIDs = Set(bastionStore.profiles.map(\.id))
        return preset.root.bastionProfileIDs.allSatisfy(availableProfileIDs.contains)
    }

    @discardableResult
    func launch(_ preset: WorkspaceLaunchPreset) -> Bool {
        guard canLaunch(preset) else { return false }
        let root = Self.buildLaunchNode(from: preset.root, settings: aiSettings, bastionStore: bastionStore)
        let tab = TerminalTab(root: root, customTitle: preset.name)
        refreshBroadcastHandlers(for: tab)
        tabs.append(tab)
        selectedTabID = tab.id
        saveLayout()
        RuntimeLog.info("workspace.preset.launched", fields: [
            "pane_count": String(preset.root.paneCount),
            "remote_pane_count": String(preset.root.bastionProfileIDs.count)
        ])
        return true
    }

    func closeActivePane() {
        closePane(activeTab.focusedPaneID)
    }

    func closePane(_ paneID: UUID) {
        let tab = activeTab
        let sessions = tab.root.allSessions
        if sessions.count <= 1 {
            closeTab(tab.id)
            return
        }
        tab.sessionToShutdown(paneID)?.shutdown()
        if let updated = tab.root.removing(targetID: paneID) {
            tab.root = updated
            if tab.root.session(withID: tab.focusedPaneID) == nil {
                tab.focusedPaneID = updated.allSessions.first!.id
            }
            if updated.allSessions.count <= 1 {
                tab.isPaneZoomed = false
                tab.isBroadcastInput = false
            }
            refreshBroadcastHandlers(for: tab)
        }
        saveLayout()
    }

    func toggleActivePaneZoom() {
        let tab = activeTab
        guard tab.root.allSessions.count > 1 else {
            tab.isPaneZoomed = false
            return
        }
        tab.isPaneZoomed.toggle()
    }

    func toggleBroadcastInput() {
        let tab = activeTab
        guard tab.root.allSessions.count > 1 else {
            tab.isBroadcastInput = false
            return
        }
        tab.isBroadcastInput.toggle()
    }

    func refreshBroadcastHandlers(for tab: TerminalTab) {
        let sessions = tab.root.allSessions
        for session in sessions {
            session.onLongCommandFinished = { [weak self, weak tab, weak session] failed in
                guard let self, let tab, let session else { return }
                if self.selectedTabID != tab.id {
                    session.hasUnreadCompletion = true
                    session.unreadCompletionFailed = failed
                }
            }
            session.onBroadcastInput = { [weak tab, weak session] text in
                guard let tab, let session, tab.isBroadcastInput else { return }
                for peer in tab.root.allSessions where peer.id != session.id {
                    peer.sendInput(text, propagateBroadcast: false)
                }
            }
            session.onBroadcastInterrupt = { [weak tab, weak session] in
                guard let tab, let session, tab.isBroadcastInput else { return }
                for peer in tab.root.allSessions where peer.id != session.id {
                    peer.sendInterrupt(propagateBroadcast: false)
                }
            }
            session.onBroadcastPaste = { [weak tab, weak session] text in
                guard let tab, let session, tab.isBroadcastInput else { return }
                for peer in tab.root.allSessions where peer.id != session.id {
                    peer.sendPaste(text, propagateBroadcast: false)
                }
            }
        }
    }

    func saveLayout() {
        let persistedTabs = tabs.map { tab in
            PersistedTab(
                customTitle: tab.customTitle,
                root: Self.persistSplitNode(tab.root)
            )
        }
        let selectedIdx = tabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        let payload = PersistedWorkspace(tabs: persistedTabs, selectedTabIndex: selectedIdx)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: Self.layoutStorageKey)
        }
    }

    private static func persistSplitNode(_ node: SplitNode) -> PersistedSplitNode {
        switch node {
        case .leaf(let session):
            return .leaf(
                cwd: session.blockStore.currentDirectory,
                isClassicRaw: session.isClassicRawMode,
                bastionProfileID: session.activeBastionProfile?.id
            )
        case .split(_, let axis, let first, let second):
            return .split(axis: axis, first: persistSplitNode(first), second: persistSplitNode(second))
        }
    }

    private static func makeLaunchNode(from node: SplitNode) -> WorkspaceLaunchNode {
        switch node {
        case .leaf(let session):
            return .leaf(
                cwd: session.blockStore.currentDirectory,
                isClassicRaw: session.isClassicRawMode,
                bastionProfileID: session.activeBastionProfile?.id
            )
        case .split(_, let axis, let first, let second):
            return .split(
                axis: axis,
                first: makeLaunchNode(from: first),
                second: makeLaunchNode(from: second)
            )
        }
    }

    private static func buildLaunchNode(
        from node: WorkspaceLaunchNode,
        settings: AISettingsModel,
        bastionStore: BastionStore
    ) -> SplitNode {
        switch node {
        case .leaf(let cwd, let isClassicRaw, let profileID):
            let validCWD = FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory()
            let profile = profileID.flatMap { id in bastionStore.profiles.first { $0.id == id } }
            let session = TerminalSessionController(
                settings: settings,
                bastionStore: bastionStore,
                initialDirectory: validCWD,
                bastionProfile: profile
            )
            session.isClassicRawMode = isClassicRaw
            return .leaf(session)
        case .split(let axis, let first, let second):
            return .split(
                id: UUID(),
                axis: axis,
                first: buildLaunchNode(from: first, settings: settings, bastionStore: bastionStore),
                second: buildLaunchNode(from: second, settings: settings, bastionStore: bastionStore)
            )
        }
    }

    private static func buildSplitNode(
        from persisted: PersistedSplitNode,
        settings: AISettingsModel,
        bastionStore: BastionStore
    ) -> SplitNode {
        switch persisted {
        case .leaf(let cwd, let isClassicRaw, let bastionProfileID):
            let validCWD = FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory()
            let bastionProfile = bastionProfileID.flatMap { id in
                bastionStore.profiles.first { $0.id == id }
            }
            let session = TerminalSessionController(
                settings: settings,
                bastionStore: bastionStore,
                initialDirectory: validCWD,
                bastionProfile: bastionProfile
            )
            session.isClassicRawMode = isClassicRaw
            return .leaf(session)
        case .split(let axis, let first, let second):
            return .split(
                id: UUID(),
                axis: axis,
                first: buildSplitNode(from: first, settings: settings, bastionStore: bastionStore),
                second: buildSplitNode(from: second, settings: settings, bastionStore: bastionStore)
            )
        }
    }

    private static func loadPersistedWorkspace() -> PersistedWorkspace? {
        guard let data = UserDefaults.standard.data(forKey: layoutStorageKey) else { return nil }
        return try? JSONDecoder().decode(PersistedWorkspace.self, from: data)
    }

    private func saveLaunchPresets() {
        guard let data = try? JSONEncoder().encode(launchPresets) else { return }
        UserDefaults.standard.set(data, forKey: Self.launchPresetsStorageKey)
    }

    func focusNextPane() {
        let tab = activeTab
        let sessions = tab.root.allSessions
        guard sessions.count > 1,
              let idx = sessions.firstIndex(where: { $0.id == tab.focusedPaneID }) else { return }
        let next = sessions[(idx + 1) % sessions.count]
        tab.focusedPaneID = next.id
    }

    func focusPreviousPane() {
        let tab = activeTab
        let sessions = tab.root.allSessions
        guard sessions.count > 1,
              let idx = sessions.firstIndex(where: { $0.id == tab.focusedPaneID }) else { return }
        let prev = sessions[(idx - 1 + sessions.count) % sessions.count]
        tab.focusedPaneID = prev.id
    }

    func selectTab(atOneBasedIndex index: Int) {
        let zeroIdx = index - 1
        guard tabs.indices.contains(zeroIdx) else { return }
        selectedTabID = tabs[zeroIdx].id
    }
}

private extension TerminalTab {
    func sessionToShutdown(_ id: UUID) -> TerminalSessionController? {
        root.session(withID: id)
    }
}
