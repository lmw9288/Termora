import Foundation

/// High-level semantic events extracted from the raw PTY byte stream.
public enum SemanticEvent: Equatable, Sendable {
    /// OSC 133;A - Prompt rendering started.
    case promptStart
    /// OSC 133;B - User command input started (prompt finished).
    case commandInputStart
    /// OSC 633;E;<cmd> - Exact command line reported by preexec hook.
    case commandLine(String)
    /// OSC 133;C - Command execution started; subsequent text belongs to command output.
    case commandExecuted
    /// OSC 133;D;<exitCode> - Command execution finished.
    case commandFinished(exitCode: Int32?)
    /// OSC 7;file://host/path - Shell working directory updated.
    case workingDirectoryChanged(String)
    /// CSI ?1049h / ?1049l (or ?47/?1047) - Alternate screen buffer toggled (vim/htop/less).
    case alternateScreenChanged(Bool)
    /// Plain printable output text (ANSI sequences stripped) from PTY stdout/stderr.
    case outputText(String)
    /// Raw ground + SGR ANSI bytes for styled Block rendering.
    case ansiOutputBytes(Data)
}

/// Streaming parser that extracts OSC 133 / OSC 633;E / OSC 7 semantic boundaries,
/// alternate-screen toggles, and plain stripped text from arbitrary byte chunks
/// (handling sequences split across read boundaries).
public final class SemanticStreamScanner: @unchecked Sendable {
    private enum State {
        case ground
        case escape
        case oscString
        case oscEscape
        case csiEntry
        case csiParam
        case dcsOrString
        case dcsEscape
    }

    private var state: State = .ground
    private var oscBuffer: [UInt8] = []
    private var csiBuffer: [UInt8] = []
    private var textBuffer: [UInt8] = []
    private var ansiBuffer: [UInt8] = []
    private var utf8Carry: [UInt8] = []

    public init() {}

    public func process(_ data: Data) -> [SemanticEvent] {
        process(Array(data))
    }

    public func process(_ bytes: [UInt8]) -> [SemanticEvent] {
        var events: [SemanticEvent] = []

        func flushText() {
            if !ansiBuffer.isEmpty {
                events.append(.ansiOutputBytes(Data(ansiBuffer)))
                ansiBuffer.removeAll(keepingCapacity: true)
            }
            guard !textBuffer.isEmpty else { return }
            let combined = utf8Carry + textBuffer
            textBuffer.removeAll(keepingCapacity: true)
            utf8Carry.removeAll(keepingCapacity: true)

            let (decoded, trailing) = decodeValidUTF8Prefix(combined)
            utf8Carry = trailing
            if !decoded.isEmpty {
                events.append(.outputText(decoded))
            }
        }

        for byte in bytes {
            switch state {
            case .ground:
                if byte == 0x1B { // ESC
                    state = .escape
                } else if byte == 0x0D { // CR
                    ansiBuffer.append(byte)
                    continue
                } else if byte == 0x08 { // BS
                    ansiBuffer.append(byte)
                    continue
                } else if byte == 0x07 { // BEL
                    continue
                } else if byte >= 0x20 || byte == 0x0A || byte == 0x09 {
                    textBuffer.append(byte)
                    ansiBuffer.append(byte)
                }

            case .escape:
                switch byte {
                case 0x5D: // ']' -> OSC
                    oscBuffer.removeAll(keepingCapacity: true)
                    state = .oscString
                case 0x5B: // '[' -> CSI
                    csiBuffer.removeAll(keepingCapacity: true)
                    state = .csiEntry
                case 0x50, 0x5E, 0x5F: // DCS ('P'), PM ('^'), APC ('_')
                    state = .dcsOrString
                case 0x20...0x2F: // nF escape sequence intermediates; stay in escape until final byte
                    continue
                default:
                    state = .ground
                }

            case .oscString:
                if byte == 0x07 { // BEL terminates OSC
                    if let event = parseOSC(oscBuffer) {
                        flushText()
                        events.append(event)
                    }
                    oscBuffer.removeAll(keepingCapacity: true)
                    state = .ground
                } else if byte == 0x1B {
                    state = .oscEscape
                } else {
                    if oscBuffer.count < 16_384 {
                        oscBuffer.append(byte)
                    }
                }

            case .oscEscape:
                if byte == 0x5C { // '\' -> ST terminates OSC
                    if let event = parseOSC(oscBuffer) {
                        flushText()
                        events.append(event)
                    }
                    oscBuffer.removeAll(keepingCapacity: true)
                    state = .ground
                } else {
                    // Interrupted OSC; treat as new escape
                    oscBuffer.removeAll(keepingCapacity: true)
                    state = .escape
                }

            case .csiEntry, .csiParam:
                if byte >= 0x40 && byte <= 0x7E { // Final byte of CSI
                    if byte == 0x6D { // 'm' SGR -> preserve for ANSI styled block rendering
                        ansiBuffer.append(0x1B)
                        ansiBuffer.append(0x5B)
                        ansiBuffer.append(contentsOf: csiBuffer)
                        ansiBuffer.append(byte)
                    }
                    if let event = parseCSI(csiBuffer, final: byte) {
                        flushText()
                        events.append(event)
                    }
                    csiBuffer.removeAll(keepingCapacity: true)
                    state = .ground
                } else if byte == 0x1B {
                    csiBuffer.removeAll(keepingCapacity: true)
                    state = .escape
                } else {
                    if csiBuffer.count < 256 {
                        csiBuffer.append(byte)
                    }
                    state = .csiParam
                }

            case .dcsOrString:
                if byte == 0x07 {
                    state = .ground
                } else if byte == 0x1B {
                    state = .dcsEscape
                }

            case .dcsEscape:
                if byte == 0x5C {
                    state = .ground
                } else {
                    state = .dcsOrString
                }
            }
        }

        flushText()
        return events
    }

    private func parseOSC(_ bytes: [UInt8]) -> SemanticEvent? {
        guard let raw = String(bytes: bytes, encoding: .utf8) else { return nil }
        let parts = raw.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
        guard let code = parts.first else { return nil }

        switch code {
        case "133":
            guard parts.count >= 2 else { return nil }
            let kind = parts[1]
            switch kind {
            case "A":
                return .promptStart
            case "B":
                return .commandInputStart
            case "C":
                return .commandExecuted
            case "D":
                if parts.count >= 3, let exitCode = Int32(parts[2]) {
                    return .commandFinished(exitCode: exitCode)
                }
                return .commandFinished(exitCode: nil)
            default:
                return nil
            }

        case "633":
            guard parts.count >= 3, parts[1] == "E" else { return nil }
            return .commandLine(unescapeCommand(String(parts[2])))

        case "7":
            guard parts.count >= 2 else { return nil }
            let rawURI = String(parts[1])
            if let url = URL(string: rawURI), url.isFileURL {
                return .workingDirectoryChanged(url.path)
            }
            if rawURI.hasPrefix("file://") {
                let withoutScheme = String(rawURI.dropFirst("file://".count))
                if let slashIndex = withoutScheme.firstIndex(of: "/") {
                    let path = String(withoutScheme[slashIndex...])
                        .removingPercentEncoding ?? String(withoutScheme[slashIndex...])
                    return .workingDirectoryChanged(path)
                }
            }
            return nil

        default:
            return nil
        }
    }

    private func parseCSI(_ params: [UInt8], final: UInt8) -> SemanticEvent? {
        guard final == 0x68 || final == 0x6C else { return nil } // 'h' or 'l'
        guard let paramString = String(bytes: params, encoding: .ascii),
              paramString.hasPrefix("?") else {
            return nil
        }

        let codes = paramString.dropFirst().split(separator: ";")
        let altScreenCodes: Set<Substring> = ["1049", "1047", "47"]
        if codes.contains(where: { altScreenCodes.contains($0) }) {
            return .alternateScreenChanged(final == 0x68)
        }
        return nil
    }

    private func unescapeCommand(_ escaped: String) -> String {
        var result = ""
        result.reserveCapacity(escaped.count)
        var index = escaped.startIndex
        while index < escaped.endIndex {
            let ch = escaped[index]
            if ch == "\\" {
                let next = escaped.index(after: index)
                if next < escaped.endIndex {
                    switch escaped[next] {
                    case "\\":
                        result.append("\\")
                        index = escaped.index(after: next)
                        continue
                    case "n":
                        result.append("\n")
                        index = escaped.index(after: next)
                        continue
                    case "r":
                        result.append("\r")
                        index = escaped.index(after: next)
                        continue
                    case "x":
                        let hexStart = escaped.index(after: next)
                        if let hexEnd = escaped.index(hexStart, offsetBy: 2, limitedBy: escaped.endIndex),
                           let byte = UInt8(escaped[hexStart..<hexEnd], radix: 16) {
                            result.append(Character(UnicodeScalar(byte)))
                            index = hexEnd
                            continue
                        }
                    default:
                        break
                    }
                }
            }
            result.append(ch)
            index = escaped.index(after: index)
        }
        return result
    }

    /// Decodes valid UTF-8 prefix and keeps any incomplete trailing multi-byte sequence for the next chunk.
    private func decodeValidUTF8Prefix(_ bytes: [UInt8]) -> (String, [UInt8]) {
        if let full = String(bytes: bytes, encoding: .utf8) {
            return (full, [])
        }
        // Check up to 3 trailing bytes for incomplete UTF-8 sequence
        for trailingCount in 1...min(3, bytes.count) {
            let splitIndex = bytes.count - trailingCount
            let prefix = Array(bytes[..<splitIndex])
            let suffix = Array(bytes[splitIndex...])
            if isLikelyIncompleteUTF8(suffix),
               let valid = String(bytes: prefix, encoding: .utf8) {
                return (valid, suffix)
            }
        }
        // Fallback lossy decoding if invalid bytes appeared
        return (String(decoding: bytes, as: UTF8.self), [])
    }

    private func isLikelyIncompleteUTF8(_ tail: [UInt8]) -> Bool {
        guard let first = tail.first else { return false }
        if (first & 0xE0) == 0xC0 { return tail.count < 2 }
        if (first & 0xF0) == 0xE0 { return tail.count < 3 }
        if (first & 0xF8) == 0xF0 { return tail.count < 4 }
        return false
    }
}
