import Foundation
import Testing
@testable import NeuralTermCore

@Suite("TerminalEmulator Tests")
struct TerminalEmulatorTests {
    @Test("Renders text, SGR truecolor, and CJK wide characters")
    func rendersTextColorsAndWideChars() {
        let emu = TerminalEmulator(cols: 20, rows: 5)
        emu.feed(Data("\u{1B}[38;2;255;128;0mHi中文\u{1B}[0m".utf8))

        let snap = emu.snapshot()
        let row0 = snap.visibleRows[0]
        #expect(row0[0].character == "H")
        #expect(row0[0].fg == .rgb(255, 128, 0))
        #expect(row0[1].character == "i")
        #expect(row0[2].character == "中")
        #expect(row0[2].width == 2)
        #expect(row0[3].width == 0)
        #expect(row0[4].character == "文")
        #expect(row0[4].width == 2)
        #expect(row0[5].width == 0)
        #expect(snap.cursor == GridPosition(row: 0, col: 6))
    }

    @Test("Switches cleanly to alternate screen and restores primary")
    func alternateScreenPreservesPrimary() {
        let emu = TerminalEmulator(cols: 20, rows: 4)
        emu.feed(Data("primary line".utf8))
        emu.feed(Data("\u{1B}[?1049hALT".utf8))

        let altSnap = emu.snapshot()
        #expect(altSnap.isAlternateScreen)
        #expect(altSnap.visibleRows[0][0].character == "A")

        emu.feed(Data("\u{1B}[?1049l".utf8))
        let restoredSnap = emu.snapshot()
        #expect(!restoredSnap.isAlternateScreen)
        #expect(restoredSnap.visibleRows[0][0].character == "p")
    }

    @Test("Pushes scrolled primary lines into scrollback")
    func scrollbackCapturesOverflow() {
        let emu = TerminalEmulator(cols: 20, rows: 2, maxScrollback: 100)
        emu.feed(Data("line1\r\nline2\r\nline3".utf8))

        let bottom = emu.snapshot(scrollOffset: 0)
        #expect(bottom.scrollbackCount == 1)
        #expect(bottom.visibleRows[0][0].character == "l")
        #expect(bottom.visibleRows[0][4].character == "2")
        #expect(bottom.visibleRows[1][4].character == "3")

        let scrolledUp = emu.snapshot(scrollOffset: 1)
        #expect(scrolledUp.visibleRows[0][4].character == "1")
    }

    @Test("Built-in TerminalThemes provide complete 16-color ANSI palettes and resolve defaults")
    func builtInThemesResolveColors() {
        #expect(TerminalTheme.builtInThemes.count >= 8)
        for theme in TerminalTheme.builtInThemes {
            #expect(theme.ansi16.count == 16)
            #expect(TerminalColor.defaultForeground.resolveRGBA(isForeground: true, theme: theme) == theme.foreground)
            #expect(TerminalColor.defaultBackground.resolveRGBA(isForeground: false, theme: theme) == theme.background)
            #expect(TerminalColor.ansi16(1).resolveRGBA(isForeground: true, theme: theme) == theme.ansi16[1])
        }
    }

    @Test("Parses colon-separated SGR truecolor and underline subparameters")
    func parsesColonSeparatedSGR() {
        let emu = TerminalEmulator(cols: 20, rows: 4)
        emu.feed(Data("\u{1B}[38:2::10:20:30;48:2::40:50:60;4:3mA\u{1B}[58:2::1:2:3mB\u{1B}[4:0;38:2:70:80:90;48:5:196mC\u{1B}[0m".utf8))

        let row0 = emu.snapshot().visibleRows[0]
        #expect(row0[0].character == "A")
        #expect(row0[0].fg == .rgb(10, 20, 30))
        #expect(row0[0].bg == .rgb(40, 50, 60))
        #expect(row0[0].attributes.contains(.underline))

        #expect(row0[1].character == "B")
        #expect(row0[1].fg == .rgb(10, 20, 30))
        #expect(row0[1].bg == .rgb(40, 50, 60))
        #expect(row0[1].attributes.contains(.underline))

        #expect(row0[2].character == "C")
        #expect(row0[2].fg == .rgb(70, 80, 90))
        #expect(row0[2].bg == .ansi256(196))
        #expect(!row0[2].attributes.contains(.underline))
    }

    @Test("Repeats last graphic character with CSI Ps b (REP)")
    func repeatsGraphicCharacter() {
        let emu = TerminalEmulator(cols: 20, rows: 4)
        emu.feed(Data("\u{1B}[48;2;50;60;70m \u{1B}[5bX".utf8))

        let row0 = emu.snapshot().visibleRows[0]
        for col in 0..<6 {
            #expect(row0[col].character == " ")
            #expect(row0[col].bg == .rgb(50, 60, 70))
        }
        #expect(row0[6].character == "X")
    }

    @Test("Freezes snapshot during DECSET ?2026 synchronized output and answers DECRQM")
    func synchronizedOutputAndDECRQM() {
        final class ReplyRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ value: String) {
                lock.lock()
                values.append(value)
                lock.unlock()
            }
            var last: String? {
                lock.lock()
                defer { lock.unlock() }
                return values.last
            }
        }

        let emu = TerminalEmulator(cols: 20, rows: 4)
        let replies = ReplyRecorder()
        emu.onReply = { replies.append($0) }

        emu.feed(Data("OLD".utf8))
        emu.feed(Data("\u{1B}[?2026$p".utf8))
        #expect(replies.last == "\u{1B}[?2026;2$y")

        emu.feed(Data("\u{1B}[?2026h\u{1B}[1;1HNEW".utf8))
        emu.feed(Data("\u{1B}[?2026$p".utf8))
        #expect(replies.last == "\u{1B}[?2026;1$y")

        let frozen = emu.snapshot()
        #expect(frozen.visibleRows[0][0].character == "O")

        emu.feed(Data("\u{1B}[?2026l".utf8))
        let updated = emu.snapshot()
        #expect(updated.visibleRows[0][0].character == "N")
    }
}
