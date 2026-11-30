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
}
