import AppKit
import CoreText
import NeuralTermCore
import SwiftUI

struct TerminalCanvasRepresentable: NSViewRepresentable {
    let session: TerminalSessionController

    func makeNSView(context: Context) -> TerminalCanvasNSView {
        let view = TerminalCanvasNSView(session: session)
        return view
    }

    func updateNSView(_ nsView: TerminalCanvasNSView, context: Context) {
        _ = session.renderRevision
        nsView.needsDisplay = true
    }
}

final class TerminalCanvasNSView: NSView {
    private let session: TerminalSessionController

    private let baseFont: NSFont
    private let boldFont: NSFont
    private let italicFont: NSFont
    private let cellWidth: CGFloat
    private let cellHeight: CGFloat
    private let baselineOffset: CGFloat
    private let paddingX: CGFloat = 12
    private let paddingY: CGFloat = 10

    // IME marked text state
    private var markedTextStorage = NSMutableAttributedString()
    private var selectedRangeStorage = NSRange(location: 0, length: 0)
    private var markedRangeStorage = NSRange(location: NSNotFound, length: 0)
    private var handledByIME = false

    // Mouse selection state (in snapshot visible coordinates)
    private var selectionAnchor: GridPosition?
    private var selectionEnd: GridPosition?

    init(session: TerminalSessionController) {
        self.session = session
        let fontSize: CGFloat = 13.5
        let mono = NSFont(name: "SFMono-Regular", size: fontSize)
            ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        self.baseFont = mono
        self.boldFont = NSFontManager.shared.convert(mono, toHaveTrait: .boldFontMask)
        self.italicFont = NSFontManager.shared.convert(mono, toHaveTrait: .italicFontMask)

        let ctFont = mono as CTFont
        var glyph = CTFontGetGlyphWithName(ctFont, "M" as CFString)
        if glyph == 0 {
            var char: UniChar = 0x4D
            CTFontGetGlyphsForCharacters(ctFont, &char, &glyph, 1)
        }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)
        self.cellWidth = max(7, ceil(advance.width))
        let ascender = CTFontGetAscent(ctFont)
        let descender = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)
        self.cellHeight = ceil(ascender + descender + leading) + 3
        self.baselineOffset = ceil(descender + leading * 0.5) + 1.5

        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        let grid = computeGridSize()
        session.startIfNeeded(cols: grid.cols, rows: grid.rows)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let grid = computeGridSize()
        session.resize(
            cols: grid.cols,
            rows: grid.rows,
            pixelWidth: Int(max(0, newSize.width)),
            pixelHeight: Int(max(0, newSize.height))
        )
    }

    private func computeGridSize() -> (cols: Int, rows: Int) {
        let usableW = max(120, bounds.width - paddingX * 2)
        let usableH = max(80, bounds.height - paddingY * 2)
        let cols = max(20, Int(floor(usableW / cellWidth)))
        let rows = max(6, Int(floor(usableH / cellHeight)))
        return (cols, rows)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Background
        let bgRGBA = TerminalColor.defaultBackground.resolveRGBA(isForeground: false)
        ctx.setFillColor(NSColor(red: bgRGBA.r, green: bgRGBA.g, blue: bgRGBA.b, alpha: 1).cgColor)
        ctx.fill(bounds)

        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let isFocused = (window?.firstResponder === self)

        // 1. Cell backgrounds & selection highlights
        for (r, rowCells) in snap.visibleRows.enumerated() {
            let y = paddingY + CGFloat(r) * cellHeight
            for (c, cell) in rowCells.enumerated() {
                if cell.width == 0 { continue }
                let spanCols = CGFloat(max(1, Int(cell.width)))
                let rect = CGRect(
                    x: paddingX + CGFloat(c) * cellWidth,
                    y: y,
                    width: spanCols * cellWidth,
                    height: cellHeight
                )

                let isSelected = isCellSelected(row: r, col: c)
                if isSelected {
                    ctx.setFillColor(NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45).cgColor)
                    ctx.fill(rect)
                } else {
                    let isInverse = cell.attributes.contains(.inverse)
                    let effectiveBG = isInverse ? cell.fg : cell.bg
                    if effectiveBG != .defaultBackground || isInverse {
                        let rgba = effectiveBG.resolveRGBA(isForeground: isInverse)
                        ctx.setFillColor(NSColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: 1).cgColor)
                        ctx.fill(rect)
                    }
                }
            }
        }

        // 2. Cursor (only when not scrolled up)
        if snap.scrollOffset == 0 && snap.cursorVisible {
            let cx = paddingX + CGFloat(snap.cursor.col) * cellWidth
            let cy = paddingY + CGFloat(snap.cursor.row) * cellHeight
            let cursorRect = CGRect(x: cx, y: cy, width: cellWidth, height: cellHeight)
            ctx.setFillColor(NSColor(red: 0.35, green: 0.65, blue: 1.0, alpha: isFocused ? 0.75 : 0.25).cgColor)
            if isFocused {
                ctx.fill(cursorRect)
            } else {
                ctx.setStrokeColor(NSColor(red: 0.35, green: 0.65, blue: 1.0, alpha: 0.7).cgColor)
                ctx.setLineWidth(1.2)
                ctx.stroke(cursorRect.insetBy(dx: 0.6, dy: 0.6))
            }
        }

        // 3. Text glyphs
        for (r, rowCells) in snap.visibleRows.enumerated() {
            let yTop = paddingY + CGFloat(r) * cellHeight
            let baselineY = yTop + cellHeight - baselineOffset

            for (c, cell) in rowCells.enumerated() {
                if cell.width == 0 { continue }
                if cell.character == " " && !cell.attributes.contains(.underline) && !cell.attributes.contains(.strikethrough) {
                    continue
                }

                let isInverse = cell.attributes.contains(.inverse)
                let effectiveFG = isInverse ? cell.bg : cell.fg
                var rgba = effectiveFG.resolveRGBA(isForeground: !isInverse)
                if cell.attributes.contains(.dim) {
                    rgba = TerminalColor.RGBA(r: rgba.r, g: rgba.g, blue: rgba.b, alpha: 0.55)
                }

                let nsColor = NSColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
                let font = fontFor(cell.attributes)
                let x = paddingX + CGFloat(c) * cellWidth

                if cell.character != " " {
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: nsColor
                    ]
                    if cell.attributes.contains(.underline) {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if cell.attributes.contains(.strikethrough) {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                    let str = String(cell.character) as NSString
                    str.draw(at: NSPoint(x: x, y: yTop + 1), withAttributes: attrs)
                } else {
                    if cell.attributes.contains(.underline) {
                        ctx.setStrokeColor(nsColor.cgColor)
                        ctx.setLineWidth(1)
                        ctx.move(to: CGPoint(x: x, y: baselineY + 2))
                        ctx.addLine(to: CGPoint(x: x + cellWidth, y: baselineY + 2))
                        ctx.strokePath()
                    }
                }
            }
        }

        // 4. IME Marked Text (Preedit overlay)
        if markedTextStorage.length > 0 {
            let cx = paddingX + CGFloat(snap.cursor.col) * cellWidth
            let cy = paddingY + CGFloat(snap.cursor.row) * cellHeight
            let preeditText = markedTextStorage.string as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: NSColor.white,
                .backgroundColor: NSColor(red: 0.16, green: 0.22, blue: 0.34, alpha: 0.95),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ]
            preeditText.draw(at: NSPoint(x: cx, y: cy + 1), withAttributes: attrs)
        }
    }

    private func fontFor(_ attributes: CellAttributes) -> NSFont {
        if attributes.contains(.bold) { return boldFont }
        if attributes.contains(.italic) { return italicFont }
        return baseFont
    }

    // MARK: - Mouse & Scroll

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pos = gridPosition(for: convert(event.locationInWindow, from: nil))
        selectionAnchor = pos
        selectionEnd = pos
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        selectionEnd = gridPosition(for: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Int(round(event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 8.0 : 1.0)))
        if delta != 0 {
            session.scrollBy(lines: delta)
        }
    }

    private func gridPosition(for point: NSPoint) -> GridPosition {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let col = max(0, min(snap.cols - 1, Int((point.x - paddingX) / cellWidth)))
        let row = max(0, min(snap.rows - 1, Int((point.y - paddingY) / cellHeight)))
        return GridPosition(row: row, col: col)
    }

    private func normalizedSelection() -> (GridPosition, GridPosition)? {
        guard let a = selectionAnchor, let b = selectionEnd, a != b else { return nil }
        if a.row < b.row || (a.row == b.row && a.col <= b.col) {
            return (a, b)
        }
        return (b, a)
    }

    private func isCellSelected(row: Int, col: Int) -> Bool {
        guard let (start, end) = normalizedSelection() else { return false }
        if row < start.row || row > end.row { return false }
        if start.row == end.row {
            return col >= start.col && col <= end.col
        }
        if row == start.row { return col >= start.col }
        if row == end.row { return col <= end.col }
        return true
    }

    private func selectedString() -> String? {
        guard let (start, end) = normalizedSelection() else { return nil }
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        var lines: [String] = []
        for r in start.row...end.row where r < snap.visibleRows.count {
            let rowCells = snap.visibleRows[r]
            let cStart = (r == start.row) ? start.col : 0
            let cEnd = (r == end.row) ? min(end.col, rowCells.count - 1) : rowCells.count - 1
            var line = ""
            if cStart <= cEnd {
                for c in cStart...cEnd where rowCells[c].width != 0 {
                    line.append(rowCells[c].character)
                }
            }
            lines.append(line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
        }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    @objc func copy(_ sender: Any?) {
        guard let text = selectedString() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            session.sendPaste(text)
        }
    }

    // MARK: - Keyboard & NSTextInputClient

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }

        // Handle Ctrl + key directly
        if flags.contains(.control), let chars = event.charactersIgnoringModifiers?.lowercased(), let scalar = chars.unicodeScalars.first {
            let value = scalar.value
            if value >= 0x61 && value <= 0x7A { // a-z -> 0x01..0x1A
                let ctrlByte = UnicodeScalar(value - 0x60)!
                session.sendInput(String(ctrlByte))
                return
            }
            if chars == "[" { session.sendInput("\u{1B}"); return }
            if chars == "\\" { session.sendInput("\u{1C}"); return }
            if chars == "]" { session.sendInput("\u{1D}"); return }
            if chars == " " { session.sendInput("\u{00}"); return }
        }

        // Special navigation keys
        if let special = encodeSpecialKey(event) {
            session.sendInput(special)
            return
        }

        // Option as Meta/Esc
        if flags.contains(.option), let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            session.sendInput("\u{1B}\(chars)")
            return
        }

        handledByIME = false
        interpretKeyEvents([event])
        if !handledByIME, let chars = event.characters, !chars.isEmpty {
            session.sendInput(chars)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "c", selectedString() != nil {
                copy(nil)
                return true
            }
            if chars == "v" {
                paste(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func encodeSpecialKey(_ event: NSEvent) -> String? {
        let appCursor = session.emulator.isApplicationCursorKeys
        switch event.keyCode {
        case 36, 76: return "\r" // Return / Enter
        case 48: // Tab / Shift-Tab
            return event.modifierFlags.contains(.shift) ? "\u{1B}[Z" : "\t"
        case 51: return "\u{7F}" // Backspace
        case 53: return "\u{1B}" // Escape
        case 126: return appCursor ? "\u{1B}OA" : "\u{1B}[A" // Up
        case 125: return appCursor ? "\u{1B}OB" : "\u{1B}[B" // Down
        case 124: return appCursor ? "\u{1B}OC" : "\u{1B}[C" // Right
        case 123: return appCursor ? "\u{1B}OD" : "\u{1B}[D" // Left
        case 115: return "\u{1B}[H" // Home
        case 119: return "\u{1B}[F" // End
        case 116: return "\u{1B}[5~" // Page Up
        case 121: return "\u{1B}[6~" // Page Down
        case 117: return "\u{1B}[3~" // Forward Delete
        default: return nil
        }
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        handledByIME = true
        markedTextStorage = NSMutableAttributedString()
        markedRangeStorage = NSRange(location: NSNotFound, length: 0)
        let plain: String
        if let s = string as? String {
            plain = s
        } else if let attr = string as? NSAttributedString {
            plain = attr.string
        } else {
            plain = ""
        }
        if !plain.isEmpty {
            session.sendInput(plain)
        }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        handledByIME = true
        if let s = string as? String {
            markedTextStorage = NSMutableAttributedString(string: s)
        } else if let attr = string as? NSAttributedString {
            markedTextStorage = NSMutableAttributedString(attributedString: attr)
        }
        selectedRangeStorage = selectedRange
        markedRangeStorage = markedTextStorage.length > 0
            ? NSRange(location: 0, length: markedTextStorage.length)
            : NSRange(location: NSNotFound, length: 0)
        needsDisplay = true
    }

    func unmarkText() {
        markedTextStorage = NSMutableAttributedString()
        markedRangeStorage = NSRange(location: NSNotFound, length: 0)
        needsDisplay = true
    }

    func selectedRange() -> NSRange { selectedRangeStorage }
    func markedRange() -> NSRange { markedRangeStorage }
    func hasMarkedText() -> Bool { markedTextStorage.length > 0 }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .foregroundColor]
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let localRect = NSRect(
            x: paddingX + CGFloat(snap.cursor.col) * cellWidth,
            y: paddingY + CGFloat(snap.cursor.row + 1) * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
        let windowRect = convert(localRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }
}

extension TerminalCanvasNSView: @MainActor NSTextInputClient {}

private extension TerminalColor.RGBA {
    init(r: Double, g: Double, blue: Double, alpha: Double) {
        self.init(r: r, g: g, b: blue, a: alpha)
    }
}
