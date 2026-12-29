import Foundation

public struct GridPosition: Equatable, Hashable, Sendable {
    public var row: Int
    public var col: Int

    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }
}

public enum TerminalCursorStyle: Equatable, Sendable {
    case block
    case underline
    case bar
}

public struct TerminalSnapshot: Sendable {
    public let cols: Int
    public let rows: Int
    public let scrollbackCount: Int
    /// Total rows = scrollbackCount + rows (or just `rows` when alternate screen is active).
    public let visibleRows: [[TerminalCell]]
    public let cursor: GridPosition
    public let cursorVisible: Bool
    public let cursorStyle: TerminalCursorStyle
    public let isAlternateScreen: Bool
    public let scrollOffset: Int
    public let title: String
    public let applicationCursorKeys: Bool
    public let bracketedPasteMode: Bool
    public let mouseReportingEnabled: Bool
    public let sgrMouseMode: Bool
}

public struct TerminalSearchMatch: Equatable, Sendable {
    public let totalRow: Int
    public let col: Int
    public let length: Int
    public let requiredScrollOffset: Int
}

private struct TerminalReflowLine {
    var cells: [TerminalCell]
    var activeCursorOffset: Int?
    var savedCursorOffset: Int?
}

private struct TerminalReflowPosition {
    var row: Int
    var col: Int
    var pendingWrap: Bool
}

/// Self-contained VT500-compatible terminal emulator maintaining primary + scrollback
/// and alternate screen buffers, designed to back either CoreGraphics or Metal renderers.
public final class TerminalEmulator: @unchecked Sendable {
    public typealias ReplyHandler = @Sendable (String) -> Void
    public typealias TitleHandler = @Sendable (String) -> Void

    private let lock = NSLock()

    private var cols: Int
    private var rows: Int
    private let maxScrollback: Int

    private var primaryGrid: [[TerminalCell]]
    private var alternateGrid: [[TerminalCell]]
    private var scrollback: [[TerminalCell]] = []
    private var scrollbackHead = 0
    private var scrollbackCount: Int { scrollback.count - scrollbackHead }
    private var isAlternateScreen: Bool = false

    private var cursorRow: Int = 0
    private var cursorCol: Int = 0
    private var pendingWrap: Bool = false

    private var savedCursorPrimary: (row: Int, col: Int, fg: TerminalColor, bg: TerminalColor, attrs: CellAttributes) = (0, 0, .defaultForeground, .defaultBackground, [])
    private var savedCursorAlternate: (row: Int, col: Int, fg: TerminalColor, bg: TerminalColor, attrs: CellAttributes) = (0, 0, .defaultForeground, .defaultBackground, [])

    private var currentFG: TerminalColor = .defaultForeground
    private var currentBG: TerminalColor = .defaultBackground
    private var currentAttrs: CellAttributes = []

    private var scrollTop: Int = 0
    private var scrollBottom: Int

    private var autoWrapMode: Bool = true
    private var cursorVisible: Bool = true
    private var cursorStyle: TerminalCursorStyle = .block
    private var applicationCursorKeys: Bool = false
    private var bracketedPasteMode: Bool = false
    private var originMode: Bool = false
    private var mouseReportingEnabled: Bool = false
    private var sgrMouseMode: Bool = false
    private var synchronizedOutputEnabled: Bool = false
    private var synchronizedOutputStartedAt: TimeInterval = 0
    private var frozenSnapshot: TerminalSnapshot?
    private var lastGraphicCharacter: Character?
    private static let synchronizedOutputTimeout: TimeInterval = 0.25

    private enum Charset {
        case ascii
        case decSpecialGraphics
    }
    private var charsetG0: Charset = .ascii
    private var charsetG1: Charset = .ascii
    private var useG1: Bool = false

    private var title: String = "Termora"

    // Parser state
    private enum ParseState {
        case ground
        case escape
        case escapeIntermediate(UInt8)
        case csiEntry
        case oscString
        case oscEscape
        case dcsString
        case dcsEscape
    }

    private var parseState: ParseState = .ground
    private var csiBytes: [UInt8] = []
    private var oscBytes: [UInt8] = []
    private var utf8Buffer: [UInt8] = []

    public var onReply: ReplyHandler?
    public var onTitleChanged: TitleHandler?
    public var onColorQuery: ((Int) -> TerminalColor.RGBA?)?
    public var onThemeQuery: ((Int) -> TerminalColor.RGBA?)?
    public var pixelWidth: Int = 800
    public var pixelHeight: Int = 600

    public init(cols: Int = 100, rows: Int = 32, maxScrollback: Int = 5_000) {
        let safeCols = max(1, cols)
        let safeRows = max(1, rows)
        self.cols = safeCols
        self.rows = safeRows
        self.maxScrollback = maxScrollback
        self.scrollBottom = safeRows - 1
        self.primaryGrid = Self.makeBlankGrid(cols: safeCols, rows: safeRows)
        self.alternateGrid = Self.makeBlankGrid(cols: safeCols, rows: safeRows)
    }

    public func feed(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        for byte in data {
            processByte(byte)
        }
    }

    public var currentScrollbackCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return scrollbackCount
    }

    public func resize(cols newCols: Int, rows newRows: Int) {
        lock.lock()
        defer { lock.unlock() }

        let targetCols = max(1, newCols)
        let targetRows = max(1, newRows)
        pixelWidth = max(1, min(pixelWidth, Int(UInt16.max)))
        pixelHeight = max(1, min(pixelHeight, Int(UInt16.max)))
        guard targetCols != cols || targetRows != rows else { return }
        frozenSnapshot = nil

        if targetCols != cols {
            reflowPrimaryBuffer(to: targetCols, rows: targetRows, mapsActiveCursor: !isAlternateScreen)
            alternateGrid = Self.resizedGrid(alternateGrid, cols: targetCols, rows: targetRows, alignTop: false)
            cols = targetCols
            rows = targetRows
            scrollTop = 0
            scrollBottom = targetRows - 1
            if isAlternateScreen {
                cursorRow = min(max(0, cursorRow), targetRows - 1)
                cursorCol = min(max(0, cursorCol), targetCols - 1)
                pendingWrap = false
            }
            savedCursorAlternate = (
                min(max(0, savedCursorAlternate.row), targetRows - 1),
                min(max(0, savedCursorAlternate.col), targetCols - 1),
                savedCursorAlternate.fg,
                savedCursorAlternate.bg,
                savedCursorAlternate.attrs
            )
            return
        }

        if targetRows < rows {
            // Preserve top rows in scrollback instead of dropping them when shrinking window height
            let overflow = min(rows - targetRows, max(0, cursorRow - (targetRows - 1)))
            if overflow > 0 {
                for r in 0..<overflow where r < primaryGrid.count {
                    appendToScrollback(Self.resizedRow(primaryGrid[r], cols: targetCols))
                }
                primaryGrid.removeFirst(overflow)
                cursorRow = max(0, cursorRow - overflow)
            }
        } else if targetRows > rows && scrollbackCount > 0 {
            let pullCount = min(targetRows - rows, scrollbackCount)
            let pulled = scrollback.suffix(pullCount).map { Self.resizedRow($0, cols: targetCols) }
            scrollback.removeLast(pullCount)
            compactScrollbackIfNeeded()
            primaryGrid.insert(contentsOf: pulled, at: 0)
            cursorRow += pullCount
        }

        primaryGrid = Self.resizedGrid(primaryGrid, cols: targetCols, rows: targetRows, alignTop: true)
        alternateGrid = Self.resizedGrid(alternateGrid, cols: targetCols, rows: targetRows, alignTop: false)

        cols = targetCols
        rows = targetRows
        scrollTop = 0
        scrollBottom = targetRows - 1
        cursorRow = min(max(0, cursorRow), targetRows - 1)
        cursorCol = min(max(0, cursorCol), targetCols - 1)
        pendingWrap = false
    }

    private func reflowPrimaryBuffer(to newCols: Int, rows newRows: Int, mapsActiveCursor: Bool) {
        let oldCols = cols
        let oldScrollbackCount = scrollbackCount
        let activeCursorRow = mapsActiveCursor ? oldScrollbackCount + cursorRow : nil
        let savedCursorRow = oldScrollbackCount + savedCursorPrimary.row
        let sourceRows = Array(scrollback[scrollbackHead..<scrollback.count]) + primaryGrid

        var logicalLines: [TerminalReflowLine] = []
        var logicalCells: [TerminalCell] = []
        var activeCursorOffset: Int?
        var savedCursorOffset: Int?

        for (rowIndex, rowCells) in sourceRows.enumerated() {
            let continuesOnNextRow = rowCells.contains(where: \.isSoftWrapEnd)
            let activeColumn: Int? = rowIndex == activeCursorRow
                ? cursorColumnOffset(in: rowCells, col: cursorCol, pendingWrap: pendingWrap, limit: oldCols)
                : nil
            let savedColumn: Int? = rowIndex == savedCursorRow
                ? min(max(0, savedCursorPrimary.col), oldCols)
                : nil

            let lastContentColumn = rowCells.lastIndex { cell in
                cell.width != 0 && (
                    cell.character != " "
                        || cell.fg != .defaultForeground
                        || cell.bg != .defaultBackground
                        || !cell.attributes.isEmpty
                )
            }
            let lastMeaningfulLength = lastContentColumn.map { $0 + 1 } ?? 0
            let cursorRequiredLength = max(activeColumn ?? 0, savedColumn ?? 0)
            let contentLength = continuesOnNextRow
                ? rowCells.count
                : min(rowCells.count, max(lastMeaningfulLength, cursorRequiredLength))
            let offsetBeforeRow = logicalCells.count

            if let activeColumn {
                activeCursorOffset = offsetBeforeRow + activeColumn
            }
            if let savedColumn {
                savedCursorOffset = offsetBeforeRow + savedColumn
            }

            for col in 0..<contentLength {
                var cell = rowCells[col]
                cell.isSoftWrapEnd = false
                logicalCells.append(cell)
            }

            if !continuesOnNextRow {
                logicalLines.append(
                    TerminalReflowLine(
                        cells: logicalCells,
                        activeCursorOffset: activeCursorOffset,
                        savedCursorOffset: savedCursorOffset
                    )
                )
                logicalCells = []
                activeCursorOffset = nil
                savedCursorOffset = nil
            }
        }

        if !logicalCells.isEmpty || logicalLines.isEmpty {
            logicalLines.append(
                TerminalReflowLine(
                    cells: logicalCells,
                    activeCursorOffset: activeCursorOffset,
                    savedCursorOffset: savedCursorOffset
                )
            )
        }

        var reflowedRows: [[TerminalCell]] = []
        var mappedActiveCursor: TerminalReflowPosition?
        var mappedSavedCursor: TerminalReflowPosition?

        for line in logicalLines {
            let firstRow = reflowedRows.count
            var outputRow = Array(repeating: TerminalCell.blank, count: newCols)
            var outputCol = 0
            var sourceCol = 0

            if line.cells.isEmpty {
                reflowedRows.append(outputRow)
            } else {
                while sourceCol < line.cells.count {
                    let sourceCell = line.cells[sourceCol]
                    if sourceCell.width == 0 {
                        sourceCol += 1
                        continue
                    }

                    let sourceWidth = sourceCell.width == 2 ? 2 : 1
                    let cellWidth = min(sourceWidth, newCols)
                    if outputCol + cellWidth > newCols {
                        outputRow[newCols - 1].isSoftWrapEnd = true
                        reflowedRows.append(outputRow)
                        outputRow = Array(repeating: TerminalCell.blank, count: newCols)
                        outputCol = 0
                    }

                    var leadingCell = sourceCell
                    leadingCell.width = UInt8(cellWidth)
                    leadingCell.isSoftWrapEnd = false
                    outputRow[outputCol] = leadingCell

                    if cellWidth == 2 {
                        var spacer = sourceCol + 1 < line.cells.count && line.cells[sourceCol + 1].width == 0
                            ? line.cells[sourceCol + 1]
                            : TerminalCell(character: " ", width: 0, fg: sourceCell.fg, bg: sourceCell.bg, attributes: sourceCell.attributes)
                        spacer.isSoftWrapEnd = false
                        outputRow[outputCol + 1] = spacer
                        sourceCol += sourceCol + 1 < line.cells.count && line.cells[sourceCol + 1].width == 0 ? 2 : 1
                    } else {
                        sourceCol += 1
                    }

                    outputCol += cellWidth
                    if outputCol == newCols && sourceCol < line.cells.count {
                        outputRow[newCols - 1].isSoftWrapEnd = true
                        reflowedRows.append(outputRow)
                        outputRow = Array(repeating: TerminalCell.blank, count: newCols)
                        outputCol = 0
                    }
                }
                reflowedRows.append(outputRow)
            }

            if let offset = line.activeCursorOffset {
                mappedActiveCursor = reflowPosition(offset: offset, in: line.cells, firstRow: firstRow, cols: newCols)
            }
            if let offset = line.savedCursorOffset {
                mappedSavedCursor = reflowPosition(offset: offset, in: line.cells, firstRow: firstRow, cols: newCols)
            }
        }

        while reflowedRows.count < newRows {
            reflowedRows.append(Array(repeating: TerminalCell.blank, count: newCols))
        }

        let droppedRows = max(0, reflowedRows.count - (newRows + maxScrollback))
        if droppedRows > 0 {
            reflowedRows.removeFirst(droppedRows)
            if var activeCursor = mappedActiveCursor {
                activeCursor.row -= droppedRows
                mappedActiveCursor = activeCursor
            }
            if var savedCursor = mappedSavedCursor {
                savedCursor.row -= droppedRows
                mappedSavedCursor = savedCursor
            }
        }

        let screenStart = max(0, reflowedRows.count - newRows)
        scrollback = Array(reflowedRows[..<screenStart])
        scrollbackHead = 0
        primaryGrid = Array(reflowedRows[screenStart...])

        if let mappedActiveCursor {
            cursorRow = min(max(0, mappedActiveCursor.row - screenStart), newRows - 1)
            cursorCol = min(max(0, mappedActiveCursor.col), newCols - 1)
            pendingWrap = mappedActiveCursor.pendingWrap
        } else {
            cursorRow = min(max(0, cursorRow), newRows - 1)
            cursorCol = min(max(0, cursorCol), newCols - 1)
            pendingWrap = false
        }

        if let mappedSavedCursor {
            savedCursorPrimary.row = min(max(0, mappedSavedCursor.row - screenStart), newRows - 1)
            savedCursorPrimary.col = min(max(0, mappedSavedCursor.col), newCols - 1)
        } else {
            savedCursorPrimary.row = min(max(0, savedCursorPrimary.row), newRows - 1)
            savedCursorPrimary.col = min(max(0, savedCursorPrimary.col), newCols - 1)
        }
    }

    private func cursorColumnOffset(in row: [TerminalCell], col: Int, pendingWrap: Bool, limit: Int) -> Int {
        let safeColumn = min(max(0, col), max(0, limit - 1))
        guard pendingWrap, row.indices.contains(safeColumn) else { return safeColumn }
        return min(limit, safeColumn + max(1, Int(row[safeColumn].width)))
    }

    private func reflowPosition(offset: Int, in cells: [TerminalCell], firstRow: Int, cols: Int) -> TerminalReflowPosition {
        if offset > 0 && offset % cols == 0 {
            let precedingCell = cells[min(offset - 1, cells.count - 1)]
            let width = precedingCell.width == 0 && offset > 1 && cells[offset - 2].width == 2
                ? 2
                : max(1, Int(precedingCell.width))
            return TerminalReflowPosition(row: firstRow + offset / cols - 1, col: max(0, cols - width), pendingWrap: true)
        }
        return TerminalReflowPosition(row: firstRow + offset / cols, col: offset % cols, pendingWrap: false)
    }

    public func snapshot(scrollOffset: Int = 0) -> TerminalSnapshot {
        lock.lock()
        defer { lock.unlock() }

        if synchronizedOutputEnabled {
            if ProcessInfo.processInfo.systemUptime - synchronizedOutputStartedAt >= Self.synchronizedOutputTimeout {
                synchronizedOutputEnabled = false
                synchronizedOutputStartedAt = 0
                frozenSnapshot = nil
            } else if let frozen = frozenSnapshot, scrollOffset == 0 {
                return frozen
            }
        }

        return makeSnapshotLocked(scrollOffset: scrollOffset)
    }

    private func makeSnapshotLocked(scrollOffset: Int = 0) -> TerminalSnapshot {
        if isAlternateScreen {
            return TerminalSnapshot(
                cols: cols,
                rows: rows,
                scrollbackCount: 0,
                visibleRows: alternateGrid,
                cursor: GridPosition(row: cursorRow, col: cursorCol),
                cursorVisible: cursorVisible,
                cursorStyle: cursorStyle,
                isAlternateScreen: true,
                scrollOffset: 0,
                title: title,
                applicationCursorKeys: applicationCursorKeys,
                bracketedPasteMode: bracketedPasteMode,
                mouseReportingEnabled: mouseReportingEnabled,
                sgrMouseMode: sgrMouseMode
            )
        }

        let clampedOffset = min(max(0, scrollOffset), scrollbackCount)
        let visible: [[TerminalCell]]
        if clampedOffset == 0 {
            visible = primaryGrid
        } else {
            let totalLineCount = scrollbackCount + primaryGrid.count
            let start = max(0, totalLineCount - rows - clampedOffset)
            let end = min(totalLineCount, start + rows)
            visible = (start..<end).map { index in
                index < scrollbackCount ? scrollback[scrollbackHead + index] : primaryGrid[index - scrollbackCount]
            }
        }

        return TerminalSnapshot(
            cols: cols,
            rows: rows,
            scrollbackCount: scrollbackCount,
            visibleRows: visible,
            cursor: GridPosition(row: cursorRow, col: cursorCol),
            cursorVisible: cursorVisible,
            cursorStyle: cursorStyle,
            isAlternateScreen: false,
            scrollOffset: clampedOffset,
            title: title,
            applicationCursorKeys: applicationCursorKeys,
            bracketedPasteMode: bracketedPasteMode,
            mouseReportingEnabled: mouseReportingEnabled,
            sgrMouseMode: sgrMouseMode
        )
    }

    /// Returns the rows addressed by absolute document indexes while holding the
    /// emulator lock. Callers use this together with `snapshot` metadata to copy
    /// a selection atomically, even while output is still arriving.
    public func snapshotRows(inAbsoluteRange range: Range<Int>, scrollOffset: Int = 0) -> [[TerminalCell]] {
        lock.lock()
        defer { lock.unlock() }

        if isAlternateScreen {
            let lowerBound = min(max(0, range.lowerBound), alternateGrid.count)
            let upperBound = min(max(lowerBound, range.upperBound), alternateGrid.count)
            guard lowerBound < upperBound else { return [] }
            return Array(alternateGrid[lowerBound..<upperBound])
        }

        let totalRows = scrollbackCount + primaryGrid.count
        let lowerBound = min(max(0, range.lowerBound), totalRows)
        let upperBound = min(max(lowerBound, range.upperBound), totalRows)
        guard lowerBound < upperBound else { return [] }
        _ = scrollOffset
        return (lowerBound..<upperBound).map { rowIndex in
            if rowIndex < scrollbackCount {
                return scrollback[scrollbackHead + rowIndex]
            }
            return primaryGrid[rowIndex - scrollbackCount]
        }
    }

    /// Returns terminal rows by absolute document row index, including scrollback.
    /// The range is clamped while holding the emulator lock so a selection can be
    /// copied consistently even as new output arrives.
    public func rows(inAbsoluteRange range: Range<Int>) -> [[TerminalCell]] {
        lock.lock()
        defer { lock.unlock() }

        if isAlternateScreen {
            let lowerBound = min(max(0, range.lowerBound), alternateGrid.count)
            let upperBound = min(max(lowerBound, range.upperBound), alternateGrid.count)
            guard lowerBound < upperBound else { return [] }
            return Array(alternateGrid[lowerBound..<upperBound])
        }

        let totalRows = scrollbackCount + primaryGrid.count
        let lowerBound = min(max(0, range.lowerBound), totalRows)
        let upperBound = min(max(lowerBound, range.upperBound), totalRows)
        guard lowerBound < upperBound else { return [] }
        return (lowerBound..<upperBound).map { rowIndex in
            if rowIndex < scrollbackCount {
                return scrollback[scrollbackHead + rowIndex]
            }
            return primaryGrid[rowIndex - scrollbackCount]
        }
    }

    /// Extracts recent visible/scrollback plain text for AI context in Raw/JumpServer mode.
    public func recentPlainText(maxLines: Int = 90) -> String {
        lock.lock()
        defer { lock.unlock() }

        let lineCount = isAlternateScreen ? alternateGrid.count : scrollbackCount + primaryGrid.count
        let start = max(0, lineCount - max(1, maxLines))
        var lines: [String] = []
        for index in start..<lineCount {
            let row: [TerminalCell]
            if isAlternateScreen {
                row = alternateGrid[index]
            } else if index < scrollbackCount {
                row = scrollback[scrollbackHead + index]
            } else {
                row = primaryGrid[index - scrollbackCount]
            }
            var line = ""
            for cell in row where cell.width != 0 {
                line.append(cell.character)
            }
            while line.last?.isWhitespace == true {
                line.removeLast()
            }
            lines.append(line)
        }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    public func search(query: String) -> [TerminalSearchMatch] {
        let needle = query.trimmingCharacters(in: .newlines)
        guard !needle.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }

        let allRows: [[TerminalCell]] = isAlternateScreen
            ? alternateGrid
            : (Array(scrollback[scrollbackHead..<scrollback.count]) + primaryGrid)
        let totalCount = allRows.count
        var matches: [TerminalSearchMatch] = []

        for (r, row) in allRows.enumerated() {
            var colMap: [Int] = []
            var line = ""
            for (c, cell) in row.enumerated() where cell.width != 0 {
                colMap.append(c)
                line.append(cell.character)
            }
            var searchStart = line.startIndex
            while let foundRange = line.range(of: needle, options: [.caseInsensitive], range: searchStart..<line.endIndex) {
                let charOffset = line.distance(from: line.startIndex, to: foundRange.lowerBound)
                let col = charOffset < colMap.count ? colMap[charOffset] : 0
                let offsetFromBottom: Int
                if isAlternateScreen {
                    offsetFromBottom = 0
                } else {
                    let topOfBottomView = max(0, totalCount - rows)
                    if r < topOfBottomView {
                        offsetFromBottom = min(scrollbackCount, topOfBottomView - r + max(0, rows / 2))
                    } else {
                        offsetFromBottom = 0
                    }
                }
                matches.append(TerminalSearchMatch(
                    totalRow: r,
                    col: col,
                    length: needle.count,
                    requiredScrollOffset: offsetFromBottom
                ))
                searchStart = foundRange.upperBound
            }
        }
        return matches
    }

    public var isApplicationCursorKeys: Bool {
        lock.lock()
        defer { lock.unlock() }
        return applicationCursorKeys
    }

    public var isBracketedPasteMode: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bracketedPasteMode
    }

    // MARK: - Byte & UTF-8 State Machine

    private func processByte(_ byte: UInt8) {
        switch parseState {
        case .ground:
            if byte < 0x20 {
                flushInvalidUTF8IfNeeded()
                handleControlByte(byte)
            } else if byte == 0x7F {
                // DEL ignored
                return
            } else if byte < 0x80 {
                flushInvalidUTF8IfNeeded()
                let activeCharset = useG1 ? charsetG1 : charsetG0
                if activeCharset == .decSpecialGraphics, let mapped = Self.decSpecialGraphicsMap[byte] {
                    putCharacter(mapped)
                } else {
                    putCharacter(Character(UnicodeScalar(byte)))
                }
            } else {
                utf8Buffer.append(byte)
                if let scalar = tryDecodeUTF8Buffer() {
                    putCharacter(Character(scalar))
                }
            }

        case .escape:
            handleEscapeByte(byte)

        case .escapeIntermediate(let intermediate):
            if byte >= 0x30 && byte <= 0x7E {
                let targetCharset: Charset = (byte == 0x30) ? .decSpecialGraphics : .ascii
                if intermediate == 0x28 { // '(' -> G0
                    charsetG0 = targetCharset
                } else if intermediate == 0x29 { // ')' -> G1
                    charsetG1 = targetCharset
                }
                parseState = .ground
            } else if byte == 0x1B {
                parseState = .escape
            }

        case .csiEntry:
            if byte >= 0x40 && byte <= 0x7E {
                executeCSI(final: byte)
                csiBytes.removeAll(keepingCapacity: true)
                parseState = .ground
            } else if byte == 0x1B {
                csiBytes.removeAll(keepingCapacity: true)
                parseState = .escape
            } else if byte < 0x20 {
                handleControlByte(byte)
            } else {
                if csiBytes.count < 256 {
                    csiBytes.append(byte)
                }
            }

        case .oscString:
            if byte == 0x07 {
                executeOSC()
                oscBytes.removeAll(keepingCapacity: true)
                parseState = .ground
            } else if byte == 0x1B {
                parseState = .oscEscape
            } else {
                if oscBytes.count < 16_384 {
                    oscBytes.append(byte)
                }
            }

        case .oscEscape:
            if byte == 0x5C { // ST
                executeOSC()
                oscBytes.removeAll(keepingCapacity: true)
                parseState = .ground
            } else {
                oscBytes.removeAll(keepingCapacity: true)
                parseState = .escape
                handleEscapeByte(byte)
            }

        case .dcsString:
            if byte == 0x07 {
                parseState = .ground
            } else if byte == 0x1B {
                parseState = .dcsEscape
            }

        case .dcsEscape:
            if byte == 0x5C {
                parseState = .ground
            } else {
                parseState = .dcsString
            }
        }
    }

    private func tryDecodeUTF8Buffer() -> UnicodeScalar? {
        guard let first = utf8Buffer.first else { return nil }
        let expectedLength: Int
        if (first & 0xE0) == 0xC0 { expectedLength = 2 }
        else if (first & 0xF0) == 0xE0 { expectedLength = 3 }
        else if (first & 0xF8) == 0xF0 { expectedLength = 4 }
        else {
            utf8Buffer.removeAll(keepingCapacity: true)
            return UnicodeScalar(0xFFFD)
        }

        if utf8Buffer.count < expectedLength {
            return nil
        }

        let bytes = utf8Buffer
        utf8Buffer.removeAll(keepingCapacity: true)
        if let s = String(bytes: bytes, encoding: .utf8), let scalar = s.unicodeScalars.first {
            return scalar
        }
        return UnicodeScalar(0xFFFD)
    }

    private func flushInvalidUTF8IfNeeded() {
        if !utf8Buffer.isEmpty {
            utf8Buffer.removeAll(keepingCapacity: true)
        }
    }

    private func handleControlByte(_ byte: UInt8) {
        switch byte {
        case 0x07: // BEL
            break
        case 0x08: // BS
            pendingWrap = false
            if cursorCol > 0 {
                cursorCol -= 1
            }
        case 0x09: // HT
            pendingWrap = false
            let nextTab = ((cursorCol / 8) + 1) * 8
            cursorCol = min(cols - 1, nextTab)
        case 0x0A, 0x0B, 0x0C: // LF, VT, FF
            lineFeed()
        case 0x0D: // CR
            pendingWrap = false
            cursorCol = 0
        case 0x0E: // SO -> invoke G1
            useG1 = true
        case 0x0F: // SI -> invoke G0
            useG1 = false
        case 0x1B: // ESC
            parseState = .escape
        default:
            break
        }
    }

    private func handleEscapeByte(_ byte: UInt8) {
        switch byte {
        case 0x5B: // '[' CSI
            csiBytes.removeAll(keepingCapacity: true)
            parseState = .csiEntry
        case 0x5D: // ']' OSC
            oscBytes.removeAll(keepingCapacity: true)
            parseState = .oscString
        case 0x50, 0x5E, 0x5F: // DCS, PM, APC
            parseState = .dcsString
        case 0x20...0x2F: // Intermediate bytes (e.g. ESC ( B)
            parseState = .escapeIntermediate(byte)
        case 0x37: // ESC 7 DECSC
            saveCursor()
            parseState = .ground
        case 0x38: // ESC 8 DECRC
            restoreCursor()
            parseState = .ground
        case 0x44: // ESC D IND
            lineFeed()
            parseState = .ground
        case 0x45: // ESC E NEL
            cursorCol = 0
            lineFeed()
            parseState = .ground
        case 0x4D: // ESC M RI
            reverseIndex()
            parseState = .ground
        case 0x63: // ESC c RIS
            resetState()
            parseState = .ground
        default:
            parseState = .ground
        }
    }

    // MARK: - Grid Operations

    private var activeGrid: [[TerminalCell]] {
        get { isAlternateScreen ? alternateGrid : primaryGrid }
        set {
            if isAlternateScreen {
                alternateGrid = newValue
            } else {
                primaryGrid = newValue
            }
        }
    }

    private func putCharacter(_ ch: Character) {
        let width = Self.displayWidth(of: ch)
        if width == 0 {
            // Combining mark: ignore or attach to previous non-spacer cell
            return
        }

        if pendingWrap {
            pendingWrap = false
            if autoWrapMode {
                markCurrentRowAsSoftWrapped()
                cursorCol = 0
                lineFeed()
            }
        }

        if width == 2 && cursorCol >= cols - 1 {
            if autoWrapMode {
                clearCell(row: cursorRow, col: cursorCol)
                markCurrentRowAsSoftWrapped()
                cursorCol = 0
                lineFeed()
            } else {
                return
            }
        }

        clearSoftWrapMarker(row: cursorRow)

        // Clean any wide char pair we might be overwriting
        clearWideOverlap(row: cursorRow, col: cursorCol)
        if width == 2 && cursorCol + 1 < cols {
            clearWideOverlap(row: cursorRow, col: cursorCol + 1)
        }

        var grid = activeGrid
        grid[cursorRow][cursorCol] = TerminalCell(
            character: ch,
            width: UInt8(width),
            fg: currentFG,
            bg: currentBG,
            attributes: currentAttrs
        )
        if width == 2 && cursorCol + 1 < cols {
            grid[cursorRow][cursorCol + 1] = TerminalCell(
                character: " ",
                width: 0,
                fg: currentFG,
                bg: currentBG,
                attributes: currentAttrs
            )
        }
        activeGrid = grid
        lastGraphicCharacter = ch

        if cursorCol + width >= cols {
            if autoWrapMode {
                pendingWrap = true
            }
            cursorCol = max(0, cols - width)
        } else {
            cursorCol += width
        }
    }

    private func clearWideOverlap(row: Int, col: Int) {
        var grid = activeGrid
        guard row >= 0, row < rows, col >= 0, col < cols else { return }
        let cell = grid[row][col]
        if cell.width == 0 && col - 1 >= 0 {
            grid[row][col - 1] = blankCellWithCurrentBG()
            grid[row][col] = blankCellWithCurrentBG()
        } else if cell.width == 2 && col + 1 < cols {
            grid[row][col] = blankCellWithCurrentBG()
            grid[row][col + 1] = blankCellWithCurrentBG()
        }
        activeGrid = grid
    }

    private func clearCell(row: Int, col: Int) {
        var grid = activeGrid
        guard row >= 0, row < rows, col >= 0, col < cols else { return }
        grid[row][col] = blankCellWithCurrentBG()
        activeGrid = grid
    }

    private func markCurrentRowAsSoftWrapped() {
        var grid = activeGrid
        guard grid.indices.contains(cursorRow), let lastCol = grid[cursorRow].indices.last else { return }
        grid[cursorRow][lastCol].isSoftWrapEnd = true
        activeGrid = grid
    }

    private func clearSoftWrapMarker(row: Int) {
        var grid = activeGrid
        guard grid.indices.contains(row) else { return }
        for col in grid[row].indices where grid[row][col].isSoftWrapEnd {
            grid[row][col].isSoftWrapEnd = false
        }
        activeGrid = grid
    }

    private func blankCellWithCurrentBG() -> TerminalCell {
        TerminalCell(character: " ", width: 1, fg: .defaultForeground, bg: currentBG, attributes: [])
    }

    private func lineFeed() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(top: scrollTop, bottom: scrollBottom, count: 1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        pendingWrap = false
        if cursorRow == scrollTop {
            scrollDown(top: scrollTop, bottom: scrollBottom, count: 1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUp(top: Int, bottom: Int, count: Int) {
        guard top >= 0, bottom < rows, top <= bottom, count > 0 else { return }
        var grid = activeGrid
        let clampedCount = min(count, bottom - top + 1)

        if !isAlternateScreen && top == 0 && bottom == rows - 1 {
            for i in 0..<clampedCount {
                appendToScrollback(grid[i])
            }
        }

        for r in top...(bottom - clampedCount) {
            if r + clampedCount <= bottom {
                grid[r] = grid[r + clampedCount]
            }
        }
        let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
        for r in (bottom - clampedCount + 1)...bottom {
            grid[r] = blankRow
        }
        activeGrid = grid
    }

    private func appendToScrollback(_ row: [TerminalCell]) {
        guard maxScrollback > 0 else { return }
        scrollback.append(row)
        let excessRows = scrollbackCount - maxScrollback
        if excessRows > 0 {
            scrollbackHead += excessRows
        }
        compactScrollbackIfNeeded()
    }

    private func compactScrollbackIfNeeded() {
        if scrollbackHead == scrollback.count {
            scrollback.removeAll(keepingCapacity: true)
            scrollbackHead = 0
        } else if scrollbackHead >= 1_024 {
            scrollback.removeFirst(scrollbackHead)
            scrollbackHead = 0
        }
    }

    private func clearScrollback() {
        scrollback.removeAll(keepingCapacity: true)
        scrollbackHead = 0
    }

    private func scrollDown(top: Int, bottom: Int, count: Int) {
        guard top >= 0, bottom < rows, top <= bottom, count > 0 else { return }
        var grid = activeGrid
        let clampedCount = min(count, bottom - top + 1)

        for r in stride(from: bottom, through: top + clampedCount, by: -1) {
            grid[r] = grid[r - clampedCount]
        }
        let blankRow = Array(repeating: blankCellWithCurrentBG(), count: cols)
        for r in top..<(top + clampedCount) {
            grid[r] = blankRow
        }
        activeGrid = grid
    }

    // MARK: - CSI Execution

    private func executeCSI(final: UInt8) {
        let raw = String(bytes: csiBytes, encoding: .ascii) ?? ""
        let isPrivate = raw.hasPrefix("?")
        let isSecondary = raw.hasPrefix(">")
        let cleanParamStr = (isPrivate || isSecondary) ? String(raw.dropFirst()) : raw

        // Strip intermediate characters if any (e.g. space before 'q' cursor style)
        let numericPart = cleanParamStr.prefix(while: { $0.isNumber || $0 == ";" || $0 == ":" })
        let rawParams: [Substring] = numericPart.isEmpty
            ? []
            : numericPart.split(separator: ";", omittingEmptySubsequences: false)
        let params: [Int] = rawParams.map { Int($0.split(separator: ":", maxSplits: 1).first ?? "") ?? 0 }

        func param(_ index: Int, default defaultVal: Int) -> Int {
            guard index < params.count, params[index] > 0 else { return defaultVal }
            return params[index]
        }

        if isPrivate {
            let finalChar = Character(UnicodeScalar(final))
            if finalChar == "u" {
                // Decline enhanced Kitty keyboard protocol; normal keyboard remains available.
                onReply?("\u{1B}[?0u")
                return
            }
            if finalChar == "p" && raw.hasSuffix("$") {
                let mode = params.first ?? 0
                let status = decModeReportStatus(mode)
                onReply?("\u{1B}[?\(mode);\(status)$y")
                return
            }
            if finalChar == "h" || finalChar == "l" {
                let enable = (finalChar == "h")
                for mode in params {
                    setDECMode(mode, enabled: enable)
                }
            }
            return
        }

        if isSecondary {
            if final == 0x63 { // '>' c -> Secondary DA
                onReply?("\u{1B}[>0;10;1c")
            }
            return
        }

        switch final {
        case 0x41: // A CUU
            pendingWrap = false
            cursorRow = max(scrollTop, cursorRow - param(0, default: 1))
        case 0x42: // B CUD
            pendingWrap = false
            cursorRow = min(scrollBottom, cursorRow + param(0, default: 1))
        case 0x43: // C CUF
            pendingWrap = false
            cursorCol = min(cols - 1, cursorCol + param(0, default: 1))
        case 0x44: // D CUB
            pendingWrap = false
            cursorCol = max(0, cursorCol - param(0, default: 1))
        case 0x45: // E CNL
            pendingWrap = false
            cursorRow = min(rows - 1, cursorRow + param(0, default: 1))
            cursorCol = 0
        case 0x46: // F CPL
            pendingWrap = false
            cursorRow = max(0, cursorRow - param(0, default: 1))
            cursorCol = 0
        case 0x47: // G CHA
            pendingWrap = false
            cursorCol = min(cols - 1, max(0, param(0, default: 1) - 1))
        case 0x48, 0x66: // H CUP, f HVP
            pendingWrap = false
            let r = param(0, default: 1) - 1
            let c = param(1, default: 1) - 1
            let baseRow = originMode ? scrollTop : 0
            let maxRow = originMode ? scrollBottom : rows - 1
            cursorRow = min(maxRow, max(baseRow, baseRow + r))
            cursorCol = min(cols - 1, max(0, c))
        case 0x64: // d VPA
            pendingWrap = false
            cursorRow = min(rows - 1, max(0, param(0, default: 1) - 1))
        case 0x4A: // J ED
            let mode = params.first ?? 0
            eraseInDisplay(mode: mode)
        case 0x4B: // K EL
            let mode = params.first ?? 0
            eraseInLine(mode: mode)
        case 0x4C: // L IL
            if cursorRow >= scrollTop && cursorRow <= scrollBottom {
                scrollDown(top: cursorRow, bottom: scrollBottom, count: param(0, default: 1))
            }
        case 0x4D: // M DL
            if cursorRow >= scrollTop && cursorRow <= scrollBottom {
                scrollUp(top: cursorRow, bottom: scrollBottom, count: param(0, default: 1))
            }
        case 0x40: // @ ICH
            insertCharacters(param(0, default: 1))
        case 0x50: // P DCH
            deleteCharacters(param(0, default: 1))
        case 0x58: // X ECH
            eraseCharacters(param(0, default: 1))
        case 0x62: // b REP
            if let ch = lastGraphicCharacter {
                let count = min(max(1, param(0, default: 1)), 10_000)
                for _ in 0..<count {
                    putCharacter(ch)
                }
            }
        case 0x53: // S SU
            scrollUp(top: scrollTop, bottom: scrollBottom, count: param(0, default: 1))
        case 0x54: // T SD
            scrollDown(top: scrollTop, bottom: scrollBottom, count: param(0, default: 1))
        case 0x72: // r DECSTBM
            let top = max(0, param(0, default: 1) - 1)
            let bottom = min(rows - 1, param(1, default: rows) - 1)
            if top < bottom {
                scrollTop = top
                scrollBottom = bottom
            } else {
                scrollTop = 0
                scrollBottom = rows - 1
            }
            cursorRow = originMode ? scrollTop : 0
            cursorCol = 0
            pendingWrap = false
        case 0x73: // s SCOSC
            saveCursor()
        case 0x75: // u SCORC
            restoreCursor()
        case 0x6D: // m SGR
            applySGR(rawParams.isEmpty ? ["0"] : rawParams)
        case 0x6E: // n DSR
            let mode = params.first ?? 0
            if mode == 6 {
                onReply?("\u{1B}[\(cursorRow + 1);\(cursorCol + 1)R")
            } else if mode == 5 {
                onReply?("\u{1B}[0n")
            }
        case 0x63: // c Primary DA
            onReply?("\u{1B}[?62;22c")
        case 0x74: // Window size queries; apps need these for full-screen layout
            let mode = params.first ?? 0
            switch mode {
            case 14:
                onReply?("\u{1B}[4;\(max(1, pixelHeight));\(max(1, pixelWidth))t")
            case 18:
                onReply?("\u{1B}[8;\(rows);\(cols)t")
            default:
                break
            }
        case 0x71: // q DECSCUSR when preceded by space
            if raw.hasSuffix(" ") {
                let styleParam = params.first ?? 0
                switch styleParam {
                case 0, 1, 2: cursorStyle = .block
                case 3, 4: cursorStyle = .underline
                case 5, 6: cursorStyle = .bar
                default: break
                }
            }
        default:
            break
        }
    }

    private func setDECMode(_ mode: Int, enabled: Bool) {
        switch mode {
        case 1:
            applicationCursorKeys = enabled
        case 6:
            originMode = enabled
            cursorRow = enabled ? scrollTop : 0
            cursorCol = 0
        case 7:
            autoWrapMode = enabled
        case 25:
            cursorVisible = enabled
        case 47, 1047:
            switchAlternateScreen(enabled, clearOnEnter: false)
        case 1049:
            if enabled {
                saveCursor()
                switchAlternateScreen(true, clearOnEnter: true)
            } else {
                switchAlternateScreen(false, clearOnEnter: false)
                restoreCursor()
            }
        case 1000, 1002, 1003:
            mouseReportingEnabled = enabled
        case 1006:
            sgrMouseMode = enabled
        case 2004:
            bracketedPasteMode = enabled
        case 2026:
            if enabled {
                if !synchronizedOutputEnabled {
                    frozenSnapshot = makeSnapshotLocked(scrollOffset: 0)
                }
                synchronizedOutputEnabled = true
                synchronizedOutputStartedAt = ProcessInfo.processInfo.systemUptime
            } else {
                synchronizedOutputEnabled = false
                synchronizedOutputStartedAt = 0
                frozenSnapshot = nil
            }
        default:
            break
        }
    }

    private func decModeReportStatus(_ mode: Int) -> Int {
        switch mode {
        case 1: return applicationCursorKeys ? 1 : 2
        case 6: return originMode ? 1 : 2
        case 7: return autoWrapMode ? 1 : 2
        case 25: return cursorVisible ? 1 : 2
        case 47, 1047, 1049: return isAlternateScreen ? 1 : 2
        case 1000, 1002, 1003: return mouseReportingEnabled ? 1 : 2
        case 1006: return sgrMouseMode ? 1 : 2
        case 2004: return bracketedPasteMode ? 1 : 2
        case 2026: return synchronizedOutputEnabled ? 1 : 2
        default: return 0
        }
    }

    private func switchAlternateScreen(_ enable: Bool, clearOnEnter: Bool) {
        guard enable != isAlternateScreen else { return }
        isAlternateScreen = enable
        if enable && clearOnEnter {
            alternateGrid = Self.makeBlankGrid(cols: cols, rows: rows)
            cursorRow = 0
            cursorCol = 0
        }
        scrollTop = 0
        scrollBottom = rows - 1
        pendingWrap = false
    }

    private func eraseInDisplay(mode: Int) {
        var grid = activeGrid
        let blank = blankCellWithCurrentBG()
        switch mode {
        case 0: // cursor to end
            for c in cursorCol..<cols { grid[cursorRow][c] = blank }
            for r in (cursorRow + 1)..<rows {
                grid[r] = Array(repeating: blank, count: cols)
            }
        case 1: // start to cursor
            for r in 0..<cursorRow {
                grid[r] = Array(repeating: blank, count: cols)
            }
            for c in 0...min(cursorCol, cols - 1) { grid[cursorRow][c] = blank }
        case 2, 3:
            grid = Self.makeBlankGrid(cols: cols, rows: rows, template: blank)
            if mode == 3 && !isAlternateScreen {
                clearScrollback()
            }
        default:
            break
        }
        activeGrid = grid
    }

    private func eraseInLine(mode: Int) {
        var grid = activeGrid
        let blank = blankCellWithCurrentBG()
        switch mode {
        case 0:
            for c in cursorCol..<cols { grid[cursorRow][c] = blank }
        case 1:
            for c in 0...min(cursorCol, cols - 1) { grid[cursorRow][c] = blank }
        case 2:
            grid[cursorRow] = Array(repeating: blank, count: cols)
        default:
            break
        }
        activeGrid = grid
    }

    private func insertCharacters(_ count: Int) {
        var grid = activeGrid
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        var row = grid[cursorRow]
        row.removeLast(n)
        row.insert(contentsOf: Array(repeating: blankCellWithCurrentBG(), count: n), at: cursorCol)
        grid[cursorRow] = row
        activeGrid = grid
    }

    private func deleteCharacters(_ count: Int) {
        var grid = activeGrid
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        var row = grid[cursorRow]
        row.removeSubrange(cursorCol..<(cursorCol + n))
        row.append(contentsOf: Array(repeating: blankCellWithCurrentBG(), count: n))
        grid[cursorRow] = row
        activeGrid = grid
    }

    private func eraseCharacters(_ count: Int) {
        var grid = activeGrid
        let end = min(cols, cursorCol + count)
        for c in cursorCol..<end {
            grid[cursorRow][c] = blankCellWithCurrentBG()
        }
        activeGrid = grid
    }

    private func applySGR(_ rawParams: [Substring]) {
        var i = 0
        while i < rawParams.count {
            let token = rawParams[i]
            if token.contains(":") {
                let sub = token.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
                let code = (sub.first ?? nil) ?? 0
                switch code {
                case 4:
                    let style = sub.count > 1 ? (sub[1] ?? 0) : 1
                    if style == 0 {
                        currentAttrs.remove(.underline)
                    } else {
                        currentAttrs.insert(.underline)
                    }
                case 38:
                    if let color = Self.parseColonExtendedColor(sub) {
                        currentFG = color
                    }
                case 48:
                    if let color = Self.parseColonExtendedColor(sub) {
                        currentBG = color
                    }
                case 58, 59:
                    // Safely ignore underline color sequences so subparameters aren't misread as resets.
                    break
                default:
                    applySGRCode(code)
                }
                i += 1
                continue
            }

            let code = Int(token) ?? 0
            switch code {
            case 38:
                if i + 2 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 5 {
                    currentFG = .ansi256(UInt8(clamping: Int(rawParams[i + 2]) ?? 0))
                    i += 2
                } else if i + 4 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 2 {
                    currentFG = .rgb(
                        UInt8(clamping: Int(rawParams[i + 2]) ?? 0),
                        UInt8(clamping: Int(rawParams[i + 3]) ?? 0),
                        UInt8(clamping: Int(rawParams[i + 4]) ?? 0)
                    )
                    i += 4
                }
            case 48:
                if i + 2 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 5 {
                    currentBG = .ansi256(UInt8(clamping: Int(rawParams[i + 2]) ?? 0))
                    i += 2
                } else if i + 4 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 2 {
                    currentBG = .rgb(
                        UInt8(clamping: Int(rawParams[i + 2]) ?? 0),
                        UInt8(clamping: Int(rawParams[i + 3]) ?? 0),
                        UInt8(clamping: Int(rawParams[i + 4]) ?? 0)
                    )
                    i += 4
                }
            case 58:
                if i + 2 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 5 {
                    i += 2
                } else if i + 4 < rawParams.count, (Int(rawParams[i + 1]) ?? -1) == 2 {
                    i += 4
                }
            case 59:
                break
            default:
                applySGRCode(code)
            }
            i += 1
        }
    }

    private func applySGRCode(_ code: Int) {
        switch code {
        case 0:
            currentFG = .defaultForeground
            currentBG = .defaultBackground
            currentAttrs = []
        case 1: currentAttrs.insert(.bold)
        case 2: currentAttrs.insert(.dim)
        case 3: currentAttrs.insert(.italic)
        case 4: currentAttrs.insert(.underline)
        case 7: currentAttrs.insert(.inverse)
        case 9: currentAttrs.insert(.strikethrough)
        case 22: currentAttrs.remove([.bold, .dim])
        case 23: currentAttrs.remove(.italic)
        case 24: currentAttrs.remove(.underline)
        case 27: currentAttrs.remove(.inverse)
        case 29: currentAttrs.remove(.strikethrough)
        case 30...37:
            currentFG = .ansi16(UInt8(code - 30))
        case 39:
            currentFG = .defaultForeground
        case 40...47:
            currentBG = .ansi16(UInt8(code - 40))
        case 49:
            currentBG = .defaultBackground
        case 90...97:
            currentFG = .ansi16(UInt8(code - 90 + 8))
        case 100...107:
            currentBG = .ansi16(UInt8(code - 100 + 8))
        default:
            break
        }
    }

    private static func parseColonExtendedColor(_ sub: [Int?]) -> TerminalColor? {
        guard sub.count >= 3, let kind = sub[1] else { return nil }
        if kind == 5 {
            return .ansi256(UInt8(clamping: sub[2] ?? 0))
        }
        if kind == 2 {
            // Supports both 38:2:r:g:b and ISO 8613-6 38:2:colorspace:r:g:b (including empty colorspace 38:2::r:g:b).
            if sub.count >= 6 {
                return .rgb(
                    UInt8(clamping: sub[3] ?? 0),
                    UInt8(clamping: sub[4] ?? 0),
                    UInt8(clamping: sub[5] ?? 0)
                )
            } else if sub.count >= 5 {
                return .rgb(
                    UInt8(clamping: sub[2] ?? 0),
                    UInt8(clamping: sub[3] ?? 0),
                    UInt8(clamping: sub[4] ?? 0)
                )
            }
        }
        return nil
    }

    private func executeOSC() {
        guard let raw = String(bytes: oscBytes, encoding: .utf8) else { return }
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard let code = Int(parts.first ?? "") else { return }
        // OSC 10;? / 11;? / 12;? / 4;N;? are required by modern TUI apps to
        // align their generated color scheme with the terminal theme.
        switch code {
        case 10, 11, 12:
            guard parts.count >= 2, parts[1] == "?" else { return }
            let kind = code == 10 ? 0 : (code == 11 ? 1 : 2)
            let color: TerminalColor.RGBA
            switch kind {
            case 0:
                color = onThemeQuery?(0) ?? TerminalTheme.githubDark.foreground
            case 1:
                color = onThemeQuery?(1) ?? TerminalTheme.githubDark.background
            default:
                color = onThemeQuery?(2) ?? TerminalTheme.githubDark.cursor
            }
            onReply?(Self.colorReply(code: code, color: color))
            return
        case 4:
            guard parts.count >= 3, let index = Int(parts[1]), parts[2].hasSuffix("?"),
                  let queriedColor = onColorQuery?(index) else { break }
            onReply?(Self.colorReply(code: index, color: queriedColor, palette: true))
            return
        default:
            break
        }
        let titleParts = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard titleParts.count == 2 else { return }
        if parts[0] == "0" || parts[0] == "2" {
            let newTitle = String(titleParts[1])
            title = newTitle
            onTitleChanged?(newTitle)
        }
    }

    private static func colorReply(code: Int, color: TerminalColor.RGBA, palette: Bool = false) -> String {
        func component(_ value: Double) -> Int {
            Int((min(1, max(0, value)) * 65_535).rounded())
        }
        let payload = String(
            format: "%04x/%04x/%04x",
            component(color.r), component(color.g), component(color.b)
        )
        return palette
            ? "\u{1B}]4;\(code);rgb:\(payload)\u{1B}\\"
            : "\u{1B}]\(code);rgb:\(payload)\u{1B}\\"
    }

    private func saveCursor() {
        let state = (cursorRow, cursorCol, currentFG, currentBG, currentAttrs)
        if isAlternateScreen {
            savedCursorAlternate = state
        } else {
            savedCursorPrimary = state
        }
    }

    private func restoreCursor() {
        let state = isAlternateScreen ? savedCursorAlternate : savedCursorPrimary
        cursorRow = min(rows - 1, max(0, state.row))
        cursorCol = min(cols - 1, max(0, state.col))
        currentFG = state.fg
        currentBG = state.bg
        currentAttrs = state.attrs
        pendingWrap = false
    }

    private func resetState() {
        primaryGrid = Self.makeBlankGrid(cols: cols, rows: rows)
        alternateGrid = Self.makeBlankGrid(cols: cols, rows: rows)
        isAlternateScreen = false
        cursorRow = 0
        cursorCol = 0
        pendingWrap = false
        currentFG = .defaultForeground
        currentBG = .defaultBackground
        currentAttrs = []
        scrollTop = 0
        scrollBottom = rows - 1
        autoWrapMode = true
        cursorVisible = true
        cursorStyle = .block
        applicationCursorKeys = false
        bracketedPasteMode = false
        originMode = false
        mouseReportingEnabled = false
        sgrMouseMode = false
        synchronizedOutputEnabled = false
        synchronizedOutputStartedAt = 0
        frozenSnapshot = nil
        lastGraphicCharacter = nil
        charsetG0 = .ascii
        charsetG1 = .ascii
        useG1 = false
    }

    private static let decSpecialGraphicsMap: [UInt8: Character] = [
        0x60: "◆", 0x61: "▒", 0x66: "°", 0x67: "±",
        0x6A: "┘", 0x6B: "┐", 0x6C: "┌", 0x6D: "└",
        0x6E: "┼", 0x6F: "⎺", 0x70: "⎻", 0x71: "─",
        0x72: "⎼", 0x73: "⎽", 0x74: "├", 0x75: "┤",
        0x76: "┴", 0x77: "┬", 0x78: "│", 0x79: "≤",
        0x7A: "≥", 0x7B: "π", 0x7C: "≠", 0x7D: "£",
        0x7E: "·"
    ]

    private static func makeBlankGrid(cols: Int, rows: Int, template: TerminalCell = .blank) -> [[TerminalCell]] {
        Array(repeating: Array(repeating: template, count: cols), count: rows)
    }

    private static func resizedRow(_ row: [TerminalCell], cols: Int) -> [TerminalCell] {
        var next = Array(repeating: TerminalCell.blank, count: cols)
        let copyCols = min(row.count, cols)
        for c in 0..<copyCols {
            next[c] = row[c]
        }
        return next
    }

    private static func resizedGrid(_ grid: [[TerminalCell]], cols: Int, rows: Int, alignTop: Bool = false) -> [[TerminalCell]] {
        var next = makeBlankGrid(cols: cols, rows: rows)
        let copyRows = min(grid.count, rows)
        let offset = alignTop ? 0 : max(0, grid.count - copyRows)
        for r in 0..<copyRows {
            let srcRow = grid[offset + r]
            let copyCols = min(srcRow.count, cols)
            for c in 0..<copyCols {
                next[r][c] = srcRow[c]
            }
        }
        return next
    }

    /// Computes terminal display column width (1 for ASCII/normal, 2 for CJK/Emoji, 0 for combining marks).
    public static func displayWidth(of ch: Character) -> Int {
        guard let first = ch.unicodeScalars.first else { return 1 }
        let v = first.value
        if v < 0x20 || v == 0x7F { return 0 }
        if v < 0x0300 { return 1 }

        // Combining diacritical marks
        if (0x0300...0x036F).contains(v) || (0xFE00...0xFE0F).contains(v) || (0x200B...0x200D).contains(v) {
            return 0
        }

        // Wide CJK, Hangul, Fullwidth, Emoji blocks
        if (0x1100...0x115F).contains(v)
            || (0x2E80...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v) {
            return 2
        }
        return 1
    }
}
