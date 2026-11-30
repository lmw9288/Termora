import Foundation
import NeuralTermCore
import Observation

public enum SplitAxis: Sendable {
    case horizontal // side-by-side (left | right)
    case vertical   // stacked (top / bottom)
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

    init(initialSession: TerminalSessionController) {
        self.root = .leaf(initialSession)
        self.focusedPaneID = initialSession.id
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
    let aiSettings = AISettingsModel()
    let bastionStore = BastionStore()
    let snippetStore = SnippetStore()
    var tabs: [TerminalTab] = []
    var selectedTabID: UUID

    init() {
        let firstSession = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore)
        let firstTab = TerminalTab(initialSession: firstSession)
        self.tabs = [firstTab]
        self.selectedTabID = firstTab.id
    }

    var activeTab: TerminalTab {
        tabs.first(where: { $0.id == selectedTabID }) ?? tabs[0]
    }

    var activeSession: TerminalSessionController {
        activeTab.focusedSession
    }

    func newTab() {
        let cwd = activeSession.blockStore.currentDirectory
        let session = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore, initialDirectory: cwd)
        let tab = TerminalTab(initialSession: session)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func connectBastion(_ profile: BastionProfile) {
        let session = TerminalSessionController(
            settings: aiSettings,
            bastionStore: bastionStore,
            bastionProfile: profile
        )
        let tab = TerminalTab(initialSession: session)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        for s in tabs[idx].root.allSessions {
            s.shutdown()
        }
        tabs.remove(at: idx)
        if tabs.isEmpty {
            let fresh = TerminalTab(initialSession: TerminalSessionController(settings: aiSettings, bastionStore: bastionStore))
            tabs = [fresh]
            selectedTabID = fresh.id
        } else if selectedTabID == id {
            selectedTabID = tabs[min(idx, tabs.count - 1)].id
        }
    }

    func splitActivePane(axis: SplitAxis) {
        let tab = activeTab
        let cwd = tab.focusedSession.blockStore.currentDirectory
        let newSession = TerminalSessionController(settings: aiSettings, bastionStore: bastionStore, initialDirectory: cwd)
        tab.root = tab.root.splitting(targetID: tab.focusedPaneID, axis: axis, newSession: newSession)
        tab.focusedPaneID = newSession.id
    }

    func closeActivePane() {
        let tab = activeTab
        let sessions = tab.root.allSessions
        if sessions.count <= 1 {
            closeTab(tab.id)
            return
        }
        let targetID = tab.focusedPaneID
        tab.sessionToShutdown(targetID)?.shutdown()
        if let updated = tab.root.removing(targetID: targetID) {
            tab.root = updated
            tab.focusedPaneID = updated.allSessions.first!.id
        }
    }

    func focusNextPane() {
        let tab = activeTab
        let sessions = tab.root.allSessions
        guard sessions.count > 1,
              let idx = sessions.firstIndex(where: { $0.id == tab.focusedPaneID }) else { return }
        let next = sessions[(idx + 1) % sessions.count]
        tab.focusedPaneID = next.id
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
