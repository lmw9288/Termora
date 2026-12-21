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
    let automaticTitle: String?
    let root: PersistedSplitNode
    let rawConversations: [[PersistedAIConversationTurn]]
    let archivedConversationMetadata: [[PersistedArchivedAIConversation]]

    private enum CodingKeys: String, CodingKey {
        case customTitle
        case automaticTitle
        case root
        case rawConversations
        case archivedConversationMetadata
    }

    init(
        customTitle: String?,
        automaticTitle: String?,
        root: PersistedSplitNode,
        rawConversations: [[PersistedAIConversationTurn]] = [],
        archivedConversationMetadata: [[PersistedArchivedAIConversation]] = []
    ) {
        self.customTitle = customTitle
        self.automaticTitle = automaticTitle
        self.root = root
        self.rawConversations = rawConversations
        self.archivedConversationMetadata = archivedConversationMetadata
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        customTitle = try values.decodeIfPresent(String.self, forKey: .customTitle)
        automaticTitle = try values.decodeIfPresent(String.self, forKey: .automaticTitle)
        root = try values.decode(PersistedSplitNode.self, forKey: .root)
        rawConversations = try values.decodeIfPresent([[PersistedAIConversationTurn]].self, forKey: .rawConversations) ?? []
        archivedConversationMetadata = try values.decodeIfPresent(
            [[PersistedArchivedAIConversation]].self,
            forKey: .archivedConversationMetadata
        ) ?? []
    }
}

struct PersistedAIConversationTurn: Codable {
    let id: UUID
    let role: String
    let text: String
    let screenContext: String?
    let createdAt: Date?
    let linkedCommandBlockID: UUID?

    init(_ turn: OpenAICompatibleProvider.AIConversationTurn) {
        id = turn.id
        role = turn.role
        text = String(turn.text.suffix(20_000))
        screenContext = turn.screenContext.map { String($0.suffix(12_000)) }
        createdAt = turn.createdAt
        linkedCommandBlockID = turn.linkedCommandBlockID
    }

    var restored: OpenAICompatibleProvider.AIConversationTurn {
        OpenAICompatibleProvider.AIConversationTurn(
            id: id,
            role: role,
            text: text,
            screenContext: screenContext,
            createdAt: createdAt ?? Date(),
            linkedCommandBlockID: linkedCommandBlockID
        )
    }
}

struct PersistedArchivedAIConversation: Codable {
    let id: UUID?
    let title: String?
    let startedAt: Date?
    let endedAt: Date?
    let turns: [PersistedAIConversationTurn]
}

private struct PersistedWorkspace: Codable {
    let tabs: [PersistedTab]
    let selectedTabIndex: Int
}

private struct ClosedTerminalTabSnapshot: Codable, Identifiable {
    let id: UUID
    let closedAt: Date
    let customTitle: String?
    let automaticTitle: String?
    let root: WorkspaceLaunchNode
    let focusedPaneIndex: Int
    let isPaneZoomed: Bool
    let isBroadcastInput: Bool
    let rawConversations: [[PersistedAIConversationTurn]]
    let archivedConversations: [[PersistedArchivedAIConversation]]

    private enum CodingKeys: String, CodingKey {
        case id
        case closedAt
        case customTitle
        case automaticTitle
        case root
        case focusedPaneIndex
        case isPaneZoomed
        case isBroadcastInput
        case rawConversations
        case archivedConversations
    }

    init(
        id: UUID,
        closedAt: Date,
        customTitle: String?,
        automaticTitle: String?,
        root: WorkspaceLaunchNode,
        focusedPaneIndex: Int,
        isPaneZoomed: Bool,
        isBroadcastInput: Bool,
        rawConversations: [[PersistedAIConversationTurn]] = [],
        archivedConversations: [[PersistedArchivedAIConversation]] = []
    ) {
        self.id = id
        self.closedAt = closedAt
        self.customTitle = customTitle
        self.automaticTitle = automaticTitle
        self.root = root
        self.focusedPaneIndex = focusedPaneIndex
        self.isPaneZoomed = isPaneZoomed
        self.isBroadcastInput = isBroadcastInput
        self.rawConversations = rawConversations
        self.archivedConversations = archivedConversations
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        closedAt = try values.decode(Date.self, forKey: .closedAt)
        customTitle = try values.decodeIfPresent(String.self, forKey: .customTitle)
        automaticTitle = try values.decodeIfPresent(String.self, forKey: .automaticTitle)
        root = try values.decode(WorkspaceLaunchNode.self, forKey: .root)
        focusedPaneIndex = try values.decode(Int.self, forKey: .focusedPaneIndex)
        isPaneZoomed = try values.decode(Bool.self, forKey: .isPaneZoomed)
        isBroadcastInput = try values.decode(Bool.self, forKey: .isBroadcastInput)
        rawConversations = try values.decodeIfPresent([[PersistedAIConversationTurn]].self, forKey: .rawConversations) ?? []
        archivedConversations = try values.decodeIfPresent(
            [[PersistedArchivedAIConversation]].self,
            forKey: .archivedConversations
        ) ?? []
    }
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

    func inserting(_ node: SplitNode, beside targetID: UUID, axis: SplitAxis, before: Bool) -> SplitNode {
        switch self {
        case .leaf(let session):
            guard session.id == targetID else { return self }
            let target = SplitNode.leaf(session)
            return .split(
                id: UUID(),
                axis: axis,
                first: before ? node : target,
                second: before ? target : node
            )
        case .split(let id, let existingAxis, let first, let second):
            return .split(
                id: id,
                axis: existingAxis,
                first: first.inserting(node, beside: targetID, axis: axis, before: before),
                second: second.inserting(node, beside: targetID, axis: axis, before: before)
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
    var automaticTitle: String?
    var isPaneZoomed: Bool = false
    var isBroadcastInput: Bool = false
    var persistedArchivedConversations: [[PersistedArchivedAIConversation]] = []

    init(initialSession: TerminalSessionController, automaticTitle: String? = nil) {
        self.root = .leaf(initialSession)
        self.focusedPaneID = initialSession.id
        self.automaticTitle = automaticTitle
    }

    init(root: SplitNode, customTitle: String?, automaticTitle: String? = nil) {
        self.root = root
        self.focusedPaneID = root.allSessions.first!.id
        self.customTitle = customTitle
        self.automaticTitle = automaticTitle
    }

    var focusedSession: TerminalSessionController {
        root.session(withID: focusedPaneID) ?? root.allSessions.first!
    }

    var displayTitle: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let automatic = automaticTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !automatic.isEmpty {
            return automatic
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
    private static let recentlyClosedTabsStorageKey = "Termora.RecentlyClosedTabs.v1"

    let aiSettings = AISettingsModel()
    let bastionStore = BastionStore()
    let snippetStore = SnippetStore()
    var tabs: [TerminalTab] = []
    private var recentlyClosedTabs: [ClosedTerminalTabSnapshot] = []
    @ObservationIgnored private var rawConversationSaveTask: Task<Void, Never>?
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

        if let data = UserDefaults.standard.data(forKey: Self.recentlyClosedTabsStorageKey),
           let decoded = try? JSONDecoder().decode([ClosedTerminalTabSnapshot].self, from: data) {
            self.recentlyClosedTabs = decoded
        }

        if let restored = Self.loadPersistedWorkspace(), !restored.tabs.isEmpty {
            var loadedTabs: [TerminalTab] = []
            for savedTab in restored.tabs {
                let node = Self.buildSplitNode(from: savedTab.root, settings: aiSettings, bastionStore: bastionStore)
                Self.restoreRawConversations(savedTab.rawConversations, into: node)
                let restoredTab = TerminalTab(
                    root: node,
                    customTitle: savedTab.customTitle,
                    automaticTitle: savedTab.automaticTitle
                )
                restoredTab.persistedArchivedConversations = savedTab.archivedConversationMetadata
                loadedTabs.append(restoredTab)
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

        restoreArchivedConversations()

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
        let copy = TerminalTab(initialSession: session, automaticTitle: target.automaticTitle)
        refreshBroadcastHandlers(for: copy)
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs.insert(copy, at: idx + 1)
        } else {
            tabs.append(copy)
        }
        selectedTabID = copy.id
        saveLayout()
    }

    func reorderTab(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard id != targetID,
              let sourceIndex = tabs.firstIndex(where: { $0.id == id }) else { return }

        var reorderedTabs = tabs
        let movedTab = reorderedTabs.remove(at: sourceIndex)
        guard let targetIndex = reorderedTabs.firstIndex(where: { $0.id == targetID }) else { return }
        let insertionIndex = targetIndex + (after ? 1 : 0)
        reorderedTabs.insert(movedTab, at: insertionIndex)

        guard reorderedTabs.map(\.id) != tabs.map(\.id) else { return }
        tabs = reorderedTabs
        saveLayout()
    }

    @discardableResult
    func moveTabIntoSplit(
        _ sourceTabID: UUID,
        beside targetPaneID: UUID,
        axis: SplitAxis,
        insertBefore: Bool
    ) -> Bool {
        guard tabs.count > 1,
              let sourceIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              let targetTab = tabs.first(where: { $0.root.session(withID: targetPaneID) != nil }),
              targetTab.id != sourceTabID else {
            return false
        }

        let sourceTab = tabs[sourceIndex]
        let movedRoot = sourceTab.root
        let movedFocusedPaneID = movedRoot.session(withID: sourceTab.focusedPaneID)?.id
            ?? movedRoot.allSessions.first?.id
        targetTab.isPaneZoomed = false
        targetTab.root = targetTab.root.inserting(
            movedRoot,
            beside: targetPaneID,
            axis: axis,
            before: insertBefore
        )
        if let movedFocusedPaneID {
            targetTab.focusedPaneID = movedFocusedPaneID
        }
        refreshBroadcastHandlers(for: targetTab)

        tabs.remove(at: sourceIndex)
        selectedTabID = targetTab.id
        saveLayout()
        RuntimeLog.info("workspace.tab.split_dragged", fields: [
            "axis": axis.rawValue,
            "moved_pane_count": String(movedRoot.allSessions.count),
            "target_pane_count": String(targetTab.root.allSessions.count)
        ])
        return true
    }

    var canReopenRecentlyClosedTab: Bool {
        recentlyClosedTabs.contains(where: canRestore)
    }

    @discardableResult
    func reopenRecentlyClosedTab() -> Bool {
        guard let index = recentlyClosedTabs.firstIndex(where: canRestore) else { return false }
        let snapshot = recentlyClosedTabs.remove(at: index)
        let root = Self.buildLaunchNode(from: snapshot.root, settings: aiSettings, bastionStore: bastionStore)
        Self.restoreRawConversations(snapshot.rawConversations, into: root)
        let tab = TerminalTab(root: root, customTitle: snapshot.customTitle, automaticTitle: snapshot.automaticTitle)
        tab.persistedArchivedConversations = snapshot.archivedConversations
        let sessions = root.allSessions
        let focusedIndex = min(max(snapshot.focusedPaneIndex, 0), sessions.count - 1)
        tab.focusedPaneID = sessions[focusedIndex].id
        tab.isPaneZoomed = snapshot.isPaneZoomed && sessions.count > 1
        tab.isBroadcastInput = snapshot.isBroadcastInput && sessions.count > 1
        refreshBroadcastHandlers(for: tab)
        tabs.append(tab)
        selectedTabID = tab.id
        saveRecentlyClosedTabs()
        saveLayout()
        RuntimeLog.info("workspace.tab.reopened", fields: [
            "pane_count": String(sessions.count),
            "remote_pane_count": String(snapshot.root.bastionProfileIDs.count)
        ])
        return true
    }

    func closeOtherTabs(except keepID: UUID) {
        guard tabs.count > 1 else { return }
        let closingTabs = tabs.filter { $0.id != keepID }
        rememberClosedTabs(closingTabs)
        for tab in closingTabs {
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
        rememberClosedTabs([tabs[idx]])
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
            session.onRawConversationChanged = { [weak self] in
                self?.scheduleRawConversationSave()
            }
            session.onSessionTitleGenerated = { [weak self, weak tab] title, isManual in
                guard let self, let tab else { return }
                if isManual {
                    tab.customTitle = nil
                    tab.automaticTitle = title
                    self.saveLayout()
                    return
                }
                guard tab.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
                      tab.automaticTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true else { return }
                tab.automaticTitle = title
                self.saveLayout()
            }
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

    func regenerateSessionTitle(for tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              !tab.focusedSession.isGeneratingSessionTitle else { return }
        tab.focusedSession.regenerateSessionTitle()
    }

    func saveLayout() {
        let persistedTabs = tabs.map { tab in
            PersistedTab(
                customTitle: tab.customTitle,
                automaticTitle: tab.automaticTitle,
                root: Self.persistSplitNode(tab.root),
                rawConversations: tab.root.allSessions.map(Self.persistRawConversation),
                archivedConversationMetadata: tab.root.allSessions.map(Self.persistArchivedConversation)
            )
        }
        let selectedIdx = tabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        let payload = PersistedWorkspace(tabs: persistedTabs, selectedTabIndex: selectedIdx)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: Self.layoutStorageKey)
        }
    }

    private func scheduleRawConversationSave() {
        rawConversationSaveTask?.cancel()
        rawConversationSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveLayout()
        }
    }

    private static func persistRawConversation(_ session: TerminalSessionController) -> [PersistedAIConversationTurn] {
        session.rawConversation.suffix(40).map(PersistedAIConversationTurn.init)
    }

    private static func persistArchivedConversation(_ session: TerminalSessionController) -> [PersistedArchivedAIConversation] {
        session.archivedRawConversations.suffix(12).map { item in
            PersistedArchivedAIConversation(
                id: item.id,
                title: item.title,
                startedAt: item.startedAt,
                endedAt: item.endedAt,
                turns: item.turns.suffix(80).map(PersistedAIConversationTurn.init)
            )
        }
    }

    private static func restoreRawConversations(
        _ conversations: [[PersistedAIConversationTurn]],
        into node: SplitNode
    ) {
        for (index, session) in node.allSessions.enumerated() where conversations.indices.contains(index) {
            let turns = conversations[index].map(\.restored)
                .filter { !($0.role == "assistant" && $0.text.isEmpty) }
            session.rawConversation = turns
            session.rawLastSnapshottedScreen = turns.reversed().compactMap(\.screenContext).first ?? ""
            session.isRawCommandOverlayOpen = !turns.isEmpty
        }
    }

    private func restoreArchivedConversations() {
        for tab in tabs {
            let sessions = tab.root.allSessions
            for (index, session) in sessions.enumerated() {
                let metadata: [PersistedArchivedAIConversation] = tab.persistedArchivedConversations.indices.contains(index)
                    ? tab.persistedArchivedConversations[index]
                    : []
                session.archivedRawConversations = metadata.compactMap { item in
                    let turns = item.turns
                        .map { $0.restored }
                        .filter { !($0.role == "assistant" && $0.text.isEmpty) }
                    guard !turns.isEmpty else { return nil }
                    return ArchivedAIConversation(
                        id: item.id ?? UUID(),
                        title: item.title ?? "已归档 AI 会话",
                        startedAt: item.startedAt ?? Date(),
                        endedAt: item.endedAt ?? Date(),
                        turns: turns
                    )
                }
            }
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

    private func canRestore(_ snapshot: ClosedTerminalTabSnapshot) -> Bool {
        let availableProfileIDs = Set(bastionStore.profiles.map(\.id))
        return snapshot.root.bastionProfileIDs.allSatisfy(availableProfileIDs.contains)
    }

    private func rememberClosedTabs(_ tabsToRemember: [TerminalTab]) {
        let snapshots = tabsToRemember.compactMap { tab -> ClosedTerminalTabSnapshot? in
            let sessions = tab.root.allSessions
            guard !sessions.isEmpty else { return nil }
            let focusedIndex = sessions.firstIndex(where: { $0.id == tab.focusedPaneID }) ?? 0
            return ClosedTerminalTabSnapshot(
                id: UUID(),
                closedAt: Date(),
                customTitle: tab.customTitle,
                automaticTitle: tab.automaticTitle,
                root: Self.makeLaunchNode(from: tab.root),
                focusedPaneIndex: focusedIndex,
                isPaneZoomed: tab.isPaneZoomed,
                isBroadcastInput: tab.isBroadcastInput,
                rawConversations: sessions.map(Self.persistRawConversation),
                archivedConversations: sessions.map(Self.persistArchivedConversation)
            )
        }
        guard !snapshots.isEmpty else { return }
        recentlyClosedTabs.insert(contentsOf: snapshots.reversed(), at: 0)
        recentlyClosedTabs = Array(recentlyClosedTabs.prefix(8))
        saveRecentlyClosedTabs()
    }

    private func saveRecentlyClosedTabs() {
        if let data = try? JSONEncoder().encode(recentlyClosedTabs) {
            UserDefaults.standard.set(data, forKey: Self.recentlyClosedTabsStorageKey)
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
            // Command sessions must stay in passthrough mode, even when they
            // were restored from an older persisted Block-mode workspace.
            session.isClassicRawMode = true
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
            // Keep restored and recently closed sessions consistent with the
            // current shell-only passthrough behavior.
            session.isClassicRawMode = true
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
