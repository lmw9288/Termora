import AppKit
import CoreText
import MetalKit
import NeuralTermCore
import SwiftUI

private final class PassthroughMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }
}

struct TerminalCanvasRepresentable: NSViewRepresentable {
    let session: TerminalSessionController
    let isFocusedPane: Bool
    let onFocused: () -> Void

    func makeNSView(context: Context) -> TerminalCanvasNSView {
        TerminalCanvasNSView(session: session, onFocused: onFocused)
    }

    func updateNSView(_ nsView: TerminalCanvasNSView, context: Context) {
        _ = session.renderRevision
        _ = session.settings.selectedThemeID
        _ = session.settings.windowOpacity
        if nsView.session.id != session.id {
            nsView.session = session
        }
        nsView.onFocused = onFocused
        nsView.updateFontIfNeeded(size: CGFloat(session.settings.fontSize), fontName: session.settings.fontName)
        nsView.ensureSessionStarted()
        nsView.scheduleCoalescedRedraw()
        if isFocusedPane
            && session.shouldShowRawTerminal
            && !session.isRawCommandOverlayOpen
            && !session.isSearchBarOpen
            && nsView.window?.firstResponder !== nsView {
            DispatchQueue.main.async {
                if nsView.window?.firstResponder !== nsView {
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        }
    }
}

final class TerminalCanvasNSView: NSView {
    var session: TerminalSessionController
    var onFocused: () -> Void

    private var currentFontSize: CGFloat
    private var currentFontName: String
    private var baseFont: NSFont
    private var boldFont: NSFont
    private var italicFont: NSFont
    private var cellWidth: CGFloat
    private var cellHeight: CGFloat
    private let paddingX: CGFloat = 14
    private let paddingY: CGFloat = 10

    // Coalesced 60fps frame pacing
    private var redrawPending = false
    private var lastDrawTime: CFAbsoluteTime = 0
    private var scrollAccumulator: CGFloat = 0

    // IME marked text state
    private var markedTextStorage = NSMutableAttributedString()
    private var selectedRangeStorage = NSRange(location: 0, length: 0)
    private var markedRangeStorage = NSRange(location: NSNotFound, length: 0)
    private var handledByIME = false

    // Mouse selection state
    private var selectionAnchor: GridPosition?
    private var selectionEnd: GridPosition?
    private var hasTextSelection = false
    private var pointerTrackingArea: NSTrackingArea?
    private var contextMenuURL: URL?

    private enum SelectionCategory: Equatable {
        case whitespace
        case word
        case punctuation
    }

    private static let terminalWordPunctuation = CharacterSet(charactersIn: "_./~:@+-=%#")

    // Metal GPU renderer (with transparent fallback to CGContext if unavailable)
    private var metalView: PassthroughMTKView?
    private var metalRenderer: MetalTerminalRenderer?
    private var lastSyncedGrid: (cols: Int, rows: Int) = (0, 0)

    init(session: TerminalSessionController, onFocused: @escaping () -> Void) {
        self.session = session
        self.onFocused = onFocused

        let fontSize = CGFloat(session.settings.fontSize)
        let fontName = session.settings.fontName
        self.currentFontSize = fontSize
        self.currentFontName = fontName
        let metrics = Self.buildFontMetrics(size: fontSize, fontName: fontName)
        self.baseFont = metrics.base
        self.boldFont = metrics.bold
        self.italicFont = metrics.italic
        self.cellWidth = metrics.cellWidth
        self.cellHeight = metrics.cellHeight

        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])

        if let device = MTLCreateSystemDefaultDevice(),
           let renderer = MetalTerminalRenderer(device: device) {
            let mtk = PassthroughMTKView(frame: .zero, device: device)
            mtk.autoresizingMask = [.width, .height]
            mtk.isPaused = true
            mtk.enableSetNeedsDisplay = true
            mtk.colorPixelFormat = .bgra8Unorm
            mtk.framebufferOnly = true
            mtk.wantsLayer = true
            mtk.layer?.isOpaque = false
            mtk.delegate = self
            addSubview(mtk)
            self.metalView = mtk
            self.metalRenderer = renderer
            renderer.atlas.onGlyphReady = { [weak self] in
                self?.scheduleCoalescedRedraw()
            }
        }
    }

    func updateFontIfNeeded(size newSize: CGFloat, fontName newFontName: String) {
        guard abs(newSize - currentFontSize) > 0.1 || newFontName != currentFontName else { return }
        currentFontSize = newSize
        currentFontName = newFontName
        let metrics = Self.buildFontMetrics(size: newSize, fontName: newFontName)
        baseFont = metrics.base
        boldFont = metrics.bold
        italicFont = metrics.italic
        cellWidth = metrics.cellWidth
        cellHeight = metrics.cellHeight
        metalRenderer?.atlas.clear()
        let grid = computeGridSize()
        session.resize(
            cols: grid.cols,
            rows: grid.rows,
            pixelWidth: Int(max(0, bounds.width)),
            pixelHeight: Int(max(0, bounds.height))
        )
        triggerRedraw()
    }

    private static func buildFontMetrics(size: CGFloat, fontName: String) -> (base: NSFont, bold: NSFont, italic: NSFont, cellWidth: CGFloat, cellHeight: CGFloat) {
        let mono = NSFont(name: fontName, size: size)
            ?? NSFont(name: TerminalFontSupport.defaultFontName, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = NSFontManager.shared.convert(mono, toHaveTrait: .boldFontMask)
        let italic = NSFontManager.shared.convert(mono, toHaveTrait: .italicFontMask)

        let ctFont = mono as CTFont
        var glyph = CTFontGetGlyphWithName(ctFont, "M" as CFString)
        if glyph == 0 {
            var char: UniChar = 0x4D
            CTFontGetGlyphsForCharacters(ctFont, &char, &glyph, 1)
        }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)
        let cellW = max(6, advance.width)
        let ascender = CTFontGetAscent(ctFont)
        let descender = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)
        let cellH = ceil(ascender + descender + leading) + 1
        return (mono, bold, italic, cellW, cellH)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        triggerRedraw()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        triggerRedraw()
        return ok
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensureSessionStarted()
    }

    func ensureSessionStarted() {
        guard window != nil, bounds.width >= 40, bounds.height >= 40 else { return }
        let grid = computeGridSize()
        lastSyncedGrid = grid
        session.startIfNeeded(cols: grid.cols, rows: grid.rows)
    }

    override func layout() {
        super.layout()
        metalView?.frame = bounds
        scheduleGridSyncIfNeeded(size: bounds.size)
        triggerRedraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        metalView?.frame = NSRect(origin: .zero, size: newSize)
        scheduleGridSyncIfNeeded(size: newSize)
        triggerRedraw()
    }

    private func scheduleGridSyncIfNeeded(size: NSSize) {
        guard window != nil, size.width >= 40, size.height >= 40 else { return }
        let grid = computeGridSize()
        guard grid != lastSyncedGrid else { return }
        lastSyncedGrid = grid
        let w = Int(max(0, size.width))
        let h = Int(max(0, size.height))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ensureSessionStarted()
            self.session.resize(cols: grid.cols, rows: grid.rows, pixelWidth: w, pixelHeight: h)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTrackingArea {
            removeTrackingArea(pointerTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(windowPoint: event.locationInWindow, flags: event.modifierFlags)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if let win = window {
            updateHoverCursor(windowPoint: win.mouseLocationOutsideOfEventStream, flags: event.modifierFlags)
        }
    }

    private func updateHoverCursor(windowPoint: NSPoint, flags: NSEvent.ModifierFlags) {
        let local = convert(windowPoint, from: nil)
        guard bounds.contains(local) else { return }
        if flags.contains(.command) {
            let pos = gridPosition(for: local)
            if urlAt(pos) != nil {
                NSCursor.pointingHand.set()
                return
            }
        }
        NSCursor.iBeam.set()
    }

    private func triggerRedraw() {
        if let metalView {
            metalView.needsDisplay = true
        } else {
            needsDisplay = true
        }
    }

    func scheduleCoalescedRedraw() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastDrawTime >= 0.016 {
            lastDrawTime = now
            triggerRedraw()
            return
        }
        guard !redrawPending else { return }
        redrawPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self else { return }
            self.redrawPending = false
            self.lastDrawTime = CFAbsoluteTimeGetCurrent()
            self.triggerRedraw()
        }
    }

    private func computeGridSize() -> (cols: Int, rows: Int) {
        let usableW = max(120, bounds.width - paddingX * 2)
        let usableH = max(80, bounds.height - paddingY * 2)
        let cols = max(20, Int(floor(usableW / cellWidth)))
        let rows = max(6, Int(floor(usableH / cellHeight)))
        return (cols, rows)
    }

    // MARK: - Run-Batched Drawing (CGContext Fallback)

    override func draw(_ dirtyRect: NSRect) {
        guard metalRenderer == nil else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let theme = session.settings.activeTheme
        let bg = theme.background
        ctx.setFillColor(NSColor(red: bg.r, green: bg.g, blue: bg.b, alpha: session.settings.windowOpacity).cgColor)
        ctx.fill(bounds)

        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let isFocused = (window?.firstResponder === self)

        // 1. Cell backgrounds, search highlights & selection highlights
        let visibleStartTotalRow = snap.isAlternateScreen
            ? 0
            : max(0, (snap.scrollbackCount + snap.rows) - snap.rows - snap.scrollOffset)

        for (r, rowCells) in snap.visibleRows.enumerated() {
            let y = paddingY + CGFloat(r) * cellHeight
            let absoluteRow = visibleStartTotalRow + r
            for (c, cell) in rowCells.enumerated() {
                if cell.width == 0 { continue }
                let spanCols = CGFloat(max(1, Int(cell.width)))
                let rect = CGRect(
                    x: paddingX + CGFloat(c) * cellWidth,
                    y: y,
                    width: spanCols * cellWidth,
                    height: cellHeight
                )

                if isCellSelected(row: r, col: c) {
                    let sel = theme.selection
                    ctx.setFillColor(NSColor(red: sel.r, green: sel.g, blue: sel.b, alpha: sel.a).cgColor)
                    ctx.fill(rect)
                } else if let matchColor = searchHighlightColor(absoluteRow: absoluteRow, col: c) {
                    ctx.setFillColor(matchColor)
                    ctx.fill(rect)
                } else {
                    let isInverse = cell.attributes.contains(.inverse)
                    let effectiveBG = isInverse ? cell.fg : cell.bg
                    if effectiveBG != .defaultBackground || isInverse {
                        let rgba = effectiveBG.resolveRGBA(isForeground: isInverse, theme: theme)
                        ctx.setFillColor(NSColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: 1).cgColor)
                        ctx.fill(rect)
                    }
                }
            }
        }

        // 2. Cursor (supports Block / Underline / Bar via DECSCUSR)
        if snap.scrollOffset == 0 && snap.cursorVisible {
            let cx = paddingX + CGFloat(snap.cursor.col) * cellWidth
            let cy = paddingY + CGFloat(snap.cursor.row) * cellHeight
            let cur = theme.cursor
            let cursorColor = NSColor(red: cur.r, green: cur.g, blue: cur.b, alpha: isFocused ? 0.82 : 0.30)

            switch snap.cursorStyle {
            case .block:
                let cursorRect = CGRect(x: cx, y: cy, width: cellWidth, height: cellHeight)
                if isFocused {
                    ctx.setFillColor(cursorColor.cgColor)
                    ctx.fill(cursorRect)
                } else {
                    ctx.setStrokeColor(cursorColor.cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.stroke(cursorRect.insetBy(dx: 0.6, dy: 0.6))
                }
            case .underline:
                let barRect = CGRect(x: cx, y: cy + cellHeight - 2.5, width: cellWidth, height: 2.5)
                ctx.setFillColor(cursorColor.cgColor)
                ctx.fill(barRect)
            case .bar:
                let barRect = CGRect(x: cx, y: cy + 1, width: 2.0, height: cellHeight - 2)
                ctx.setFillColor(cursorColor.cgColor)
                ctx.fill(barRect)
            }
        }

        // 3. Row-batched text runs (avoids 3000+ individual NSString.draw calls)
        for (r, rowCells) in snap.visibleRows.enumerated() {
            let yTop = paddingY + CGFloat(r) * cellHeight
            drawRowRuns(rowCells, atY: yTop, theme: theme)
        }

        // 4. IME Marked Text overlay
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

    private func drawRowRuns(_ rowCells: [TerminalCell], atY yTop: CGFloat, theme: TerminalTheme) {
        var c = 0
        while c < rowCells.count {
            let cell = rowCells[c]
            if cell.width == 0 || (cell.character == " " && !cell.attributes.contains(.underline) && !cell.attributes.contains(.strikethrough)) {
                c += 1
                continue
            }

            // Wide characters (CJK/Emoji) draw individually at their exact cell column so grid alignment stays pixel-locked
            if cell.width == 2 {
                let font = fontFor(cell.attributes)
                let rendered = TerminalFontSupport.renderableCharacter(for: cell.character, font: font)
                var attrs = attributesDict(for: cell, theme: theme)
                attrs[.font] = font
                (String(rendered) as NSString).draw(at: NSPoint(x: paddingX + CGFloat(c) * cellWidth, y: yTop + 1), withAttributes: attrs)
                c += 1
                continue
            }

            // Batch contiguous ASCII / width-1 cells sharing identical styling into one NSAttributedString draw
            let startCol = c
            let font = fontFor(cell.attributes)
            var runText = String(TerminalFontSupport.renderableCharacter(for: cell.character, font: font))
            let refFG = cell.fg
            let refBG = cell.bg
            let refAttrs = cell.attributes
            c += 1
            while c < rowCells.count {
                let next = rowCells[c]
                if next.width == 1 && next.fg == refFG && next.bg == refBG && next.attributes == refAttrs && (next.character != " " || refAttrs.contains(.underline) || refAttrs.contains(.strikethrough)) {
                    runText.append(TerminalFontSupport.renderableCharacter(for: next.character, font: font))
                    c += 1
                } else {
                    break
                }
            }

            let attrs = attributesDict(for: cell, theme: theme)
            let x = paddingX + CGFloat(startCol) * cellWidth
            (runText as NSString).draw(at: NSPoint(x: x, y: yTop + 1), withAttributes: attrs)
        }
    }

    private func attributesDict(for cell: TerminalCell, theme: TerminalTheme) -> [NSAttributedString.Key: Any] {
        let isInverse = cell.attributes.contains(.inverse)
        let effectiveFG = isInverse ? cell.bg : cell.fg
        var rgba = effectiveFG.resolveRGBA(isForeground: !isInverse, theme: theme)
        if cell.attributes.contains(.dim) {
            rgba = TerminalColor.RGBA(r: rgba.r, g: rgba.g, b: rgba.b, a: 0.55)
        }
        let nsColor = NSColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: fontFor(cell.attributes),
            .foregroundColor: nsColor
        ]
        if cell.attributes.contains(.underline) {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if cell.attributes.contains(.strikethrough) {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private func fontFor(_ attributes: CellAttributes) -> NSFont {
        if attributes.contains(.bold) { return boldFont }
        if attributes.contains(.italic) { return italicFont }
        return baseFont
    }

    // MARK: - Mouse & Smooth Scroll

    override func mouseDown(with event: NSEvent) {
        onFocused()
        window?.makeFirstResponder(self)
        let pos = gridPosition(for: convert(event.locationInWindow, from: nil))

        if event.modifierFlags.contains(.command), let url = urlAt(pos) {
            NSWorkspace.shared.open(url)
            return
        }

        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        if snap.mouseReportingEnabled && snap.sgrMouseMode {
            session.sendInput("\u{1B}[<0;\(pos.col + 1);\(pos.row + 1)M")
            return
        }

        if event.clickCount >= 3 {
            selectLine(at: pos)
            return
        }

        if event.clickCount == 2 {
            selectWord(at: pos)
            return
        }

        hasTextSelection = false
        selectionAnchor = pos
        selectionEnd = pos
        triggerRedraw()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let canRead = sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return canRead ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        let escaped = urls.map { Self.shellEscapePath($0.path) }.joined(separator: " ")
        session.sendInput(escaped + " ")
        return true
    }

    private func urlAt(_ pos: GridPosition) -> URL? {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        guard snap.visibleRows.indices.contains(pos.row) else { return nil }
        let rowCells = snap.visibleRows[pos.row]
        var colMap: [Int] = []
        var line = ""
        for (c, cell) in rowCells.enumerated() where cell.width != 0 {
            colMap.append(c)
            line.append(cell.character)
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let nsLine = line as NSString
        let matches = detector.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
        for match in matches {
            guard let url = match.url,
                  url.scheme == "http" || url.scheme == "https",
                  let range = Range(match.range, in: line) else { continue }
            let startChar = line.distance(from: line.startIndex, to: range.lowerBound)
            let endChar = line.distance(from: line.startIndex, to: range.upperBound)
            let startCol = startChar < colMap.count ? colMap[startChar] : 0
            let endCol = (endChar - 1) < colMap.count && endChar > 0 ? colMap[endChar - 1] : startCol
            if pos.col >= startCol && pos.col <= endCol {
                return url
            }
        }
        return nil
    }

    nonisolated static func shellEscapePath(_ path: String) -> String {
        if path.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"\\()[]{}$&;|<>?*!"))) == nil {
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    override func mouseUp(with event: NSEvent) {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        if snap.mouseReportingEnabled && snap.sgrMouseMode {
            let pos = gridPosition(for: convert(event.locationInWindow, from: nil))
            session.sendInput("\u{1B}[<0;\(pos.col + 1);\(pos.row + 1)m")
        }
    }

    override func mouseDragged(with event: NSEvent) {
        hasTextSelection = true
        selectionEnd = gridPosition(for: convert(event.locationInWindow, from: nil))
        triggerRedraw()
    }

    override func scrollWheel(with event: NSEvent) {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        if snap.mouseReportingEnabled && snap.sgrMouseMode && !event.modifierFlags.contains(.option) {
            let pos = gridPosition(for: convert(event.locationInWindow, from: nil))
            if event.scrollingDeltaY > 0.5 {
                session.sendInput("\u{1B}[<64;\(pos.col + 1);\(pos.row + 1)M")
            } else if event.scrollingDeltaY < -0.5 {
                session.sendInput("\u{1B}[<65;\(pos.col + 1);\(pos.row + 1)M")
            }
            return
        }
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += event.scrollingDeltaY
            let threshold = max(6.0, cellHeight * 0.65)
            let lines = Int(scrollAccumulator / threshold)
            if lines != 0 {
                scrollAccumulator -= CGFloat(lines) * threshold
                session.scrollBy(lines: lines)
            }
        } else {
            let delta = Int(round(event.scrollingDeltaY))
            if delta != 0 {
                session.scrollBy(lines: delta)
            }
        }
    }

    private func searchHighlightColor(absoluteRow: Int, col: Int) -> CGColor? {
        guard let matchIndex = searchMatchIndex(absoluteRow: absoluteRow, col: col) else { return nil }
        let isActive = matchIndex == session.activeSearchMatchIndex
        return NSColor.systemYellow.withAlphaComponent(isActive ? 0.55 : 0.25).cgColor
    }

    private func searchHighlightSIMDColor(absoluteRow: Int, col: Int) -> SIMD4<Float>? {
        guard let matchIndex = searchMatchIndex(absoluteRow: absoluteRow, col: col) else { return nil }
        let isActive = matchIndex == session.activeSearchMatchIndex
        return SIMD4<Float>(1.0, 0.84, 0.04, isActive ? 0.55 : 0.25)
    }

    private func searchMatchIndex(absoluteRow: Int, col: Int) -> Int? {
        let matches = session.searchMatches
        guard !matches.isEmpty else { return nil }

        var lower = 0
        var upper = matches.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if matches[middle].totalRow < absoluteRow {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        let rowStart = lower
        guard rowStart < matches.count, matches[rowStart].totalRow == absoluteRow else { return nil }

        lower = rowStart
        upper = matches.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if matches[middle].totalRow <= absoluteRow {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        let rowEnd = lower

        lower = rowStart
        upper = rowEnd
        while lower < upper {
            let middle = (lower + upper) / 2
            if matches[middle].col <= col {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        let candidate = lower - 1
        guard candidate >= rowStart,
              col < matches[candidate].col + matches[candidate].length else {
            return nil
        }
        return candidate
    }

    private func gridPosition(for point: NSPoint) -> GridPosition {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let col = max(0, min(snap.cols - 1, Int((point.x - paddingX) / cellWidth)))
        let row = max(0, min(snap.rows - 1, Int((point.y - paddingY) / cellHeight)))
        return GridPosition(row: row, col: col)
    }

    private func selectWord(at position: GridPosition) {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        guard snap.visibleRows.indices.contains(position.row) else { return }
        let rowCells = snap.visibleRows[position.row]
        guard let clicked = characterSpan(at: position.col, in: rowCells) else { return }

        let category = selectionCategory(for: clicked.character)
        var startCol = clicked.start
        var endCol = clicked.end

        while startCol > 0,
              let previous = characterSpan(at: startCol - 1, in: rowCells),
              selectionCategory(for: previous.character) == category {
            startCol = previous.start
        }

        while endCol + 1 < rowCells.count,
              let next = characterSpan(at: endCol + 1, in: rowCells),
              selectionCategory(for: next.character) == category {
            endCol = next.end
        }

        selectionAnchor = GridPosition(row: position.row, col: startCol)
        selectionEnd = GridPosition(row: position.row, col: endCol)
        hasTextSelection = true
        triggerRedraw()
    }

    private func selectLine(at position: GridPosition) {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        guard snap.visibleRows.indices.contains(position.row) else { return }
        let rowCells = snap.visibleRows[position.row]
        guard let lastOccupiedColumn = rowCells.indices.last(where: {
            rowCells[$0].width != 0 && !rowCells[$0].character.isWhitespace
        }) else { return }

        let lastCell = rowCells[lastOccupiedColumn]
        let endColumn = min(rowCells.count - 1, lastOccupiedColumn + max(1, Int(lastCell.width)) - 1)
        selectionAnchor = GridPosition(row: position.row, col: 0)
        selectionEnd = GridPosition(row: position.row, col: endColumn)
        hasTextSelection = true
        triggerRedraw()
    }

    private func characterSpan(at column: Int, in row: [TerminalCell]) -> (start: Int, end: Int, character: Character)? {
        guard row.indices.contains(column) else { return nil }
        var start = column
        while start > 0 && row[start].width == 0 {
            start -= 1
        }
        let cell = row[start]
        guard cell.width != 0 else { return nil }
        let end = min(row.count - 1, start + max(1, Int(cell.width)) - 1)
        return (start, end, cell.character)
    }

    private func selectionCategory(for character: Character) -> SelectionCategory {
        let scalars = character.unicodeScalars
        if !scalars.isEmpty && scalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return .whitespace
        }
        if !scalars.isEmpty && scalars.allSatisfy({
            CharacterSet.alphanumerics.contains($0) || Self.terminalWordPunctuation.contains($0)
        }) {
            return .word
        }
        return .punctuation
    }

    private func normalizedSelection() -> (GridPosition, GridPosition)? {
        guard hasTextSelection, let a = selectionAnchor, let b = selectionEnd else { return nil }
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

    @objc private func askAIWithSelection(_ sender: Any?) {
        guard let text = selectedString() else { return }
        session.askAIWithSelection(text)
    }

    @objc private func openRawAIAction(_ sender: Any?) {
        session.activateAIHelper()
    }

    @objc private func clearScreenAction(_ sender: Any?) {
        session.clearTerminal()
    }

    @objc override func selectAll(_ sender: Any?) {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        guard snap.rows > 0 && snap.cols > 0 else { return }
        selectionAnchor = GridPosition(row: 0, col: 0)
        selectionEnd = GridPosition(row: snap.rows - 1, col: snap.cols - 1)
        hasTextSelection = true
        triggerRedraw()
    }

    @objc private func openContextURL(_ sender: Any?) {
        if let url = contextMenuURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyContextURL(_ sender: Any?) {
        if let url = contextMenuURL {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let pos = gridPosition(for: convert(event.locationInWindow, from: nil))
        contextMenuURL = urlAt(pos)

        if let url = contextMenuURL {
            let host = url.host ?? url.absoluteString
            menu.addItem(NSMenuItem(title: "在浏览器打开 \(host)", action: #selector(openContextURL(_:)), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "复制链接地址", action: #selector(copyContextURL(_:)), keyEquivalent: ""))
            menu.addItem(.separator())
        }

        if let selected = selectedString(), !selected.isEmpty {
            menu.addItem(NSMenuItem(title: "复制", action: #selector(copy(_:)), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "选中内容问 AI", action: #selector(askAIWithSelection(_:)), keyEquivalent: ""))
            menu.addItem(.separator())
        } else {
            menu.addItem(NSMenuItem(title: "用当前屏幕问 AI (⌘K)", action: #selector(openRawAIAction(_:)), keyEquivalent: ""))
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem(title: "全选可见屏幕", action: #selector(selectAll(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "粘贴", action: #selector(paste(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "清屏", action: #selector(clearScreenAction(_:)), keyEquivalent: ""))
        return menu
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }

        // Control+Space is commonly bound to input-source switching. Let AppKit
        // interpret it instead of turning it into a NUL byte for the shell.
        if flags.contains(.control), event.keyCode == 49 {
            handledByIME = false
            interpretKeyEvents([event])
            return
        }

        if flags.contains(.control), let chars = event.charactersIgnoringModifiers?.lowercased(), let scalar = chars.unicodeScalars.first {
            let value = scalar.value
            if value >= 0x61 && value <= 0x7A {
                let ctrlByte = UnicodeScalar(value - 0x60)!
                session.sendInput(String(ctrlByte))
                return
            }
            if chars == "[" { session.sendInput("\u{1B}"); return }
            if chars == "\\" { session.sendInput("\u{1C}"); return }
            if chars == "]" { session.sendInput("\u{1D}"); return }
            if chars == " " { session.sendInput("\u{00}"); return }
        }

        // While an IME owns marked text, candidate navigation and confirmation keys
        // must go through AppKit before terminal key encoding (Enter, Backspace, arrows).
        if hasMarkedText() {
            handledByIME = false
            interpretKeyEvents([event])
            return
        }

        if flags.contains(.shift), (event.keyCode == 116 || event.keyCode == 121) { // Shift+PageUp / PageDown
            let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
            let step = max(1, snap.rows / 2)
            session.scrollBy(lines: event.keyCode == 116 ? step : -step)
            return
        }

        if let special = encodeSpecialKey(event) {
            session.sendInput(special)
            return
        }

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
            if chars == "a" {
                selectAll(nil)
                return true
            }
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
        case 36, 76: return "\r"
        case 48: return event.modifierFlags.contains(.shift) ? "\u{1B}[Z" : "\t"
        case 51: return "\u{7F}"
        case 53: return "\u{1B}"
        case 126: return appCursor ? "\u{1B}OA" : "\u{1B}[A"
        case 125: return appCursor ? "\u{1B}OB" : "\u{1B}[B"
        case 124: return appCursor ? "\u{1B}OC" : "\u{1B}[C"
        case 123: return appCursor ? "\u{1B}OD" : "\u{1B}[D"
        case 115: return "\u{1B}[H"
        case 119: return "\u{1B}[F"
        case 116: return "\u{1B}[5~"
        case 121: return "\u{1B}[6~"
        case 117: return "\u{1B}[3~"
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
        selectedRangeStorage = NSRange(location: plain.utf16.count, length: 0)
        triggerRedraw()
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        handledByIME = true
        if let s = string as? String {
            markedTextStorage = NSMutableAttributedString(string: s)
        } else if let attr = string as? NSAttributedString {
            markedTextStorage = NSMutableAttributedString(attributedString: attr)
        }
        let markedLength = markedTextStorage.length
        let selectionStart = min(max(0, selectedRange.location), markedLength)
        let selectionLength = min(max(0, selectedRange.length), markedLength - selectionStart)
        selectedRangeStorage = NSRange(location: selectionStart, length: selectionLength)
        markedRangeStorage = markedTextStorage.length > 0
            ? NSRange(location: 0, length: markedTextStorage.length)
            : NSRange(location: NSNotFound, length: 0)
        triggerRedraw()
    }

    func unmarkText() {
        markedTextStorage = NSMutableAttributedString()
        markedRangeStorage = NSRange(location: NSNotFound, length: 0)
        triggerRedraw()
    }

    func selectedRange() -> NSRange { selectedRangeStorage }
    func markedRange() -> NSRange { markedRangeStorage }
    func hasMarkedText() -> Bool { markedTextStorage.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [.underlineStyle, .foregroundColor] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let text = markedTextStorage.string as NSString
        let requestedLocation = range.location == NSNotFound ? selectedRangeStorage.location : range.location
        let safeLocation = min(max(0, requestedLocation), text.length)
        actualRange?.pointee = NSRange(location: safeLocation, length: 0)
        let prefix = text.substring(to: safeLocation)
        let offsetColumns = prefix.reduce(into: 0) { columns, character in
            columns += TerminalEmulator.displayWidth(of: character)
        }
        let cursorColumn = min(max(0, snap.cols - 1), snap.cursor.col + offsetColumns)
        let cursorRow = min(max(0, snap.rows - 1), snap.cursor.row)
        let localRect = NSRect(
            x: paddingX + CGFloat(cursorColumn) * cellWidth,
            y: paddingY + CGFloat(cursorRow) * cellHeight,
            width: cellWidth,
            height: cellHeight
        )
        let windowRect = convert(localRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }
}

extension TerminalCanvasNSView: @MainActor NSTextInputClient {}

extension TerminalCanvasNSView: @MainActor MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.needsDisplay = true
    }

    func draw(in view: MTKView) {
        guard let metalRenderer else { return }
        let snap = session.emulator.snapshot(scrollOffset: session.scrollOffset)
        let isFocused = (window?.firstResponder === self)
        metalRenderer.render(
            into: view,
            snapshot: snap,
            theme: session.settings.activeTheme,
            windowOpacity: session.settings.windowOpacity,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            paddingX: paddingX,
            paddingY: paddingY,
            baseFont: baseFont,
            boldFont: boldFont,
            italicFont: italicFont,
            isFocused: isFocused,
            markedText: markedTextStorage.string,
            isSelected: { [weak self] r, c in
                self?.isCellSelected(row: r, col: c) ?? false
            },
            searchHighlightColor: { [weak self] absRow, col in
                self?.searchHighlightSIMDColor(absoluteRow: absRow, col: col)
            }
        )
    }
}
