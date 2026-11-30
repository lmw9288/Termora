import Foundation
import Testing
@testable import NeuralTermCore

@Suite("PTY End-to-End Integration Tests")
struct PTYIntegrationTests {
    @Test("Spawns zsh over PTY with ZshIntegration and captures a real CommandBlock")
    @MainActor
    func capturesRealZshCommandBlock() async throws {
        let pty = PTYSession()
        let scanner = SemanticStreamScanner()
        let store = BlockStore()

        let box = LockedDataBox()

        try pty.start(
            executable: "/bin/zsh",
            arguments: ["/bin/zsh", "-i"],
            workingDirectory: "/tmp",
            cols: 80,
            rows: 24,
            enableZshIntegration: true,
            onOutput: { data in
                box.append(data)
            },
            onExit: { _ in }
        )

        // Wait briefly for zsh startup + user rc, then run a command and exit
        try await Task.sleep(for: .milliseconds(800))
        pty.write("echo neural_ok\r")
        try await Task.sleep(for: .milliseconds(500))
        pty.write("exit\r")
        try await Task.sleep(for: .milliseconds(300))
        pty.terminate()

        let rawData = box.drain()
        let events = scanner.process(rawData)
        store.apply(events)

        #expect(!rawData.isEmpty)
        #expect(store.blocks.contains(where: { block in
            block.command.contains("echo neural_ok") &&
            block.output.contains("neural_ok") &&
            block.exitCode == 0
        }))
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func drain() -> Data {
        lock.lock()
        let copy = data
        data.removeAll()
        lock.unlock()
        return copy
    }
}
