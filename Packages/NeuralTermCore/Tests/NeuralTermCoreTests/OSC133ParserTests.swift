import Foundation
import Testing
@testable import NeuralTermCore

@Suite("SemanticStreamScanner Tests")
struct OSC133ParserTests {
    @Test("Extracts full OSC 133 + OSC 633;E + OSC 7 lifecycle and strips ANSI colors")
    func fullCommandLifecycle() {
        let scanner = SemanticStreamScanner()
        let raw = "\u{1B}]7;file://example-machine/Users/testuser/my%20repo\u{07}"
            + "\u{1B}]133;A\u{07}~/my repo % \u{1B}]133;B\u{07}"
            + "\u{1B}]633;E;echo hello\\x3b echo world\u{07}"
            + "\u{1B}]133;C\u{07}"
            + "\u{1B}[32mhello\u{1B}[0m\nworld\n"
            + "\u{1B}]133;D;0\u{07}"

        let events = scanner.process(Data(raw.utf8))

        let outputCombined = events.compactMap { event -> String? in
            if case .outputText(let s) = event { return s }
            return nil
        }.joined()

        #expect(events.contains(.workingDirectoryChanged("/Users/testuser/my repo")))
        #expect(events.contains(.promptStart))
        #expect(events.contains(.commandInputStart))
        #expect(events.contains(.commandLine("echo hello; echo world")))
        #expect(events.contains(.commandExecuted))
        #expect(outputCombined.contains("hello\nworld\n"))
        #expect(events.contains(.commandFinished(exitCode: 0)))
    }

    @Test("Handles OSC and UTF-8 split across arbitrary chunk boundaries")
    func splitChunks() {
        let scanner = SemanticStreamScanner()
        let full = "\u{1B}]133;C\u{07}你好世界\n\u{1B}]133;D;42\u{07}"
        let bytes = Array(full.utf8)

        var collected: [SemanticEvent] = []
        // Feed 2 bytes at a time to stress-test state transitions and UTF-8 carry
        for i in stride(from: 0, to: bytes.count, by: 2) {
            let end = min(i + 2, bytes.count)
            collected.append(contentsOf: scanner.process(Array(bytes[i..<end])))
        }

        let combinedText = collected.compactMap { event -> String? in
            if case .outputText(let s) = event { return s }
            return nil
        }.joined()

        #expect(collected.contains(.commandExecuted))
        #expect(combinedText == "你好世界\n")
        #expect(collected.contains(.commandFinished(exitCode: 42)))
    }

    @Test("Detects alternate screen buffer enter and exit")
    func alternateScreenToggle() {
        let scanner = SemanticStreamScanner()
        let enter = scanner.process(Data("\u{1B}[?1049hvim".utf8))
        let exit = scanner.process(Data("\u{1B}[?1049l".utf8))

        #expect(enter.contains(.alternateScreenChanged(true)))
        #expect(exit.contains(.alternateScreenChanged(false)))
    }

    @Test("ANSILineBuffer preserves SGR colors and handles carriage-return overwrites")
    func ansiLineBufferColorsAndOverwrites() {
        var buf = ANSILineBuffer()
        buf.append(Data("loading 10%\rloading 100%\n\u{1B}[32mDONE\u{1B}[0m\n".utf8))

        let lines = buf.allSegments()
        #expect(lines.count == 2)
        #expect(lines[0].map(\.text).joined() == "loading 100%")
        #expect(lines[1].first?.text == "DONE")
        #expect(lines[1].first?.fg == .ansi16(2))
        #expect(buf.plainText() == "loading 100%\nDONE")
    }
}
