import Foundation

/// A styled segment of terminal output preserving ANSI SGR colors and attributes
/// for rich rendering inside CommandBlock cards.
public struct ANSISegment: Equatable, Codable, Sendable {
    public var text: String
    public var fg: TerminalColor
    public var bg: TerminalColor
    public var attributes: CellAttributes

    public init(
        text: String,
        fg: TerminalColor = .defaultForeground,
        bg: TerminalColor = .defaultBackground,
        attributes: CellAttributes = []
    ) {
        self.text = text
        self.fg = fg
        self.bg = bg
        self.attributes = attributes
    }
}

/// Parses raw PTY output (containing ANSI CSI/SGR, `\r` overwrites, and OSC sequences)
/// into clean styled segments for in-place Block rendering.
public struct ANSILineBuffer: Sendable {
    private var lines: [[ANSISegment]] = [[]]
    private var currentFG: TerminalColor = .defaultForeground
    private var currentBG: TerminalColor = .defaultBackground
    private var currentAttrs: CellAttributes = []

    private enum State {
        case ground
        case escape
        case csi
        case osc
        case oscEscape
    }

    private var state: State = .ground
    private var csiBytes: [UInt8] = []
    private var textBytes: [UInt8] = []
    private var utf8Carry: [UInt8] = []
    private var pendingCarriageReturn: Bool = false

    public init() {}

    public mutating func append(_ data: Data) {
        for byte in data {
            processByte(byte)
        }
        flushText()
    }

    public func allSegments(maxLines: Int = 600, maxCharacters: Int? = nil) -> [[ANSISegment]] {
        let visibleLines = lines.suffix(maxLines)
        guard let maxCharacters else {
            return trimTrailingBlankLines(Array(visibleLines))
        }

        var remaining = max(0, maxCharacters)
        var result: [[ANSISegment]] = []
        for line in visibleLines {
            var visibleSegments: [ANSISegment] = []
            for segment in line {
                guard remaining > 0 else { break }
                let characterCount = segment.text.count
                if characterCount <= remaining {
                    visibleSegments.append(segment)
                    remaining -= characterCount
                } else {
                    var clipped = segment
                    clipped.text = String(segment.text.prefix(remaining))
                    visibleSegments.append(clipped)
                    remaining = 0
                    break
                }
            }
            result.append(visibleSegments)
            if remaining == 0 { break }
        }
        return trimTrailingBlankLines(result)
    }

    public func plainText() -> String {
        let trimmed = trimTrailingBlankLines(lines)
        return trimmed.map { row in row.map(\.text).joined() }.joined(separator: "\n")
    }

    private mutating func processByte(_ byte: UInt8) {
        switch state {
        case .ground:
            if byte == 0x1B {
                flushText()
                state = .escape
            } else if byte == 0x0D { // CR -> defer overwrite until printable text arrives on the same line
                flushText()
                pendingCarriageReturn = true
            } else if byte == 0x0A { // LF -> advance to new line without erasing CRLF line
                flushText()
                pendingCarriageReturn = false
                lines.append([])
                if lines.count > 2_000 {
                    lines.removeFirst(lines.count - 2_000)
                }
            } else if byte == 0x08 { // BS -> drop last char of current segment if any
                flushText()
                if !lines.isEmpty, var lastSeg = lines[lines.count - 1].popLast(), !lastSeg.text.isEmpty {
                    lastSeg.text.removeLast()
                    if !lastSeg.text.isEmpty {
                        lines[lines.count - 1].append(lastSeg)
                    }
                }
            } else if byte == 0x09 || byte >= 0x20 {
                if pendingCarriageReturn {
                    pendingCarriageReturn = false
                    if !lines.isEmpty {
                        lines[lines.count - 1].removeAll(keepingCapacity: true)
                    }
                }
                textBytes.append(byte)
            }

        case .escape:
            switch byte {
            case 0x5B: // '[' CSI
                csiBytes.removeAll(keepingCapacity: true)
                state = .csi
            case 0x5D: // ']' OSC
                state = .osc
            default:
                state = .ground
            }

        case .csi:
            if byte >= 0x40 && byte <= 0x7E {
                if byte == 0x6D { // 'm' SGR
                    applySGR()
                }
                csiBytes.removeAll(keepingCapacity: true)
                state = .ground
            } else if byte == 0x1B {
                csiBytes.removeAll(keepingCapacity: true)
                state = .escape
            } else if csiBytes.count < 128 {
                csiBytes.append(byte)
            }

        case .osc:
            if byte == 0x07 {
                state = .ground
            } else if byte == 0x1B {
                state = .oscEscape
            }

        case .oscEscape:
            state = (byte == 0x5C) ? .ground : .osc
        }
    }

    private mutating func flushText() {
        guard !textBytes.isEmpty else { return }
        let combined = utf8Carry + textBytes
        textBytes.removeAll(keepingCapacity: true)
        utf8Carry.removeAll(keepingCapacity: true)

        let decoded: String
        if let s = String(bytes: combined, encoding: .utf8) {
            decoded = s
        } else {
            var resolved = ""
            for trailingCount in 1...min(3, combined.count) {
                let split = combined.count - trailingCount
                if let valid = String(bytes: combined[..<split], encoding: .utf8) {
                    resolved = valid
                    utf8Carry = Array(combined[split...])
                    break
                }
            }
            if resolved.isEmpty && utf8Carry.isEmpty {
                decoded = String(decoding: combined, as: UTF8.self)
            } else {
                decoded = resolved
            }
        }

        guard !decoded.isEmpty else { return }
        let seg = ANSISegment(text: decoded, fg: currentFG, bg: currentBG, attributes: currentAttrs)
        if lines.isEmpty { lines.append([]) }
        if let last = lines[lines.count - 1].last,
           last.fg == seg.fg && last.bg == seg.bg && last.attributes == seg.attributes {
            lines[lines.count - 1][lines[lines.count - 1].count - 1].text.append(decoded)
        } else {
            lines[lines.count - 1].append(seg)
        }
    }

    private mutating func applySGR() {
        let raw = String(bytes: csiBytes, encoding: .ascii) ?? ""
        let params: [Int] = raw.isEmpty
            ? [0]
            : raw.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var i = 0
        while i < params.count {
            let code = params[i]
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
            case 30...37: currentFG = .ansi16(UInt8(code - 30))
            case 38:
                if i + 2 < params.count && params[i + 1] == 5 {
                    currentFG = .ansi256(UInt8(clamping: params[i + 2])); i += 2
                } else if i + 4 < params.count && params[i + 1] == 2 {
                    currentFG = .rgb(UInt8(clamping: params[i + 2]), UInt8(clamping: params[i + 3]), UInt8(clamping: params[i + 4])); i += 4
                }
            case 39: currentFG = .defaultForeground
            case 40...47: currentBG = .ansi16(UInt8(code - 40))
            case 48:
                if i + 2 < params.count && params[i + 1] == 5 {
                    currentBG = .ansi256(UInt8(clamping: params[i + 2])); i += 2
                } else if i + 4 < params.count && params[i + 1] == 2 {
                    currentBG = .rgb(UInt8(clamping: params[i + 2]), UInt8(clamping: params[i + 3]), UInt8(clamping: params[i + 4])); i += 4
                }
            case 49: currentBG = .defaultBackground
            case 90...97: currentFG = .ansi16(UInt8(code - 90 + 8))
            case 100...107: currentBG = .ansi16(UInt8(code - 100 + 8))
            default: break
            }
            i += 1
        }
    }

    private func trimTrailingBlankLines(_ input: [[ANSISegment]]) -> [[ANSISegment]] {
        var copy = input
        while let last = copy.last, last.allSatisfy({ $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
            if copy.count == 1 { break }
            copy.removeLast()
        }
        return copy
    }
}
