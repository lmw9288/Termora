import Foundation
import Testing
@testable import NeuralTermCore

@Suite("BlockStore Tests")
struct BlockStoreTests {
    @Test("Builds structured CommandBlocks and tracks failures")
    @MainActor
    func recordsSuccessAndFailureBlocks() {
        let store = BlockStore(initialDirectory: "/tmp")

        store.apply([
            .workingDirectoryChanged("/Users/testuser/project"),
            .promptStart,
            .commandInputStart,
            .commandLine("ls -la"),
            .commandExecuted,
            .outputText("README.md\n"),
            .commandFinished(exitCode: 0)
        ])

        store.apply([
            .promptStart,
            .commandInputStart,
            .commandLine("git bogus"),
            .commandExecuted,
            .outputText("git: 'bogus' is not a git command.\n"),
            .commandFinished(exitCode: 1)
        ])

        #expect(store.currentDirectory == "/Users/testuser/project")
        #expect(store.blocks.count == 2)

        let first = store.blocks[0]
        #expect(first.command == "ls -la")
        #expect(first.cwd == "/Users/testuser/project")
        #expect(first.output == "README.md")
        #expect(first.exitCode == 0)
        #expect(!first.isFailed)
        #expect(!first.isRunning)

        let second = store.blocks[1]
        #expect(second.command == "git bogus")
        #expect(second.exitCode == 1)
        #expect(second.isFailed)
    }

    @Test("Ignores output while alternate screen is active")
    @MainActor
    func ignoresAltScreenOutput() {
        let store = BlockStore(initialDirectory: "/tmp")

        store.apply([
            .commandLine("vim notes.md"),
            .commandExecuted,
            .alternateScreenChanged(true),
            .outputText("VIM FULLSCREEN BUFFER CONTENT"),
            .alternateScreenChanged(false),
            .commandFinished(exitCode: 0)
        ])

        #expect(store.blocks.count == 1)
        #expect(store.blocks[0].output.isEmpty)
        #expect(!store.isAlternateScreenActive)
    }
}
