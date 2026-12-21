import Foundation

public enum TerminalColor: Equatable, Hashable, Codable, Sendable {
    case defaultForeground
    case defaultBackground
    case ansi16(UInt8)
    case ansi256(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    public struct RGBA: Equatable, Hashable, Codable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double
        public let a: Double

        public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }

        public init(hex: UInt32, alpha: Double = 1.0) {
            self.r = Double((hex >> 16) & 0xFF) / 255.0
            self.g = Double((hex >> 8) & 0xFF) / 255.0
            self.b = Double(hex & 0xFF) / 255.0
            self.a = alpha
        }
    }

    /// Resolves this terminal color into an RGBA value using the provided theme (defaults to GitHub Dark).
    public func resolveRGBA(isForeground: Bool, theme: TerminalTheme = .githubDark) -> RGBA {
        switch self {
        case .defaultForeground:
            return theme.foreground
        case .defaultBackground:
            return theme.background
        case .ansi16(let idx):
            let i = Int(idx) & 0x0F
            if theme.ansi16.indices.contains(i) {
                return theme.ansi16[i]
            }
            return Self.ansi16Palette[i]
        case .ansi256(let idx):
            if idx < 16 {
                let i = Int(idx)
                return theme.ansi16.indices.contains(i) ? theme.ansi16[i] : Self.ansi16Palette[i]
            }
            return Self.resolve256(idx)
        case .rgb(let r, let g, let b):
            return RGBA(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0)
        }
    }

    private static let ansi16Palette: [RGBA] = [
        RGBA(hex: 0x1E222A), // 0 black
        RGBA(hex: 0xF85149), // 1 red
        RGBA(hex: 0x3FB950), // 2 green
        RGBA(hex: 0xD29922), // 3 yellow
        RGBA(hex: 0x58A6FF), // 4 blue
        RGBA(hex: 0xBC8CFF), // 5 magenta
        RGBA(hex: 0x39C5CF), // 6 cyan
        RGBA(hex: 0xB1BAC4), // 7 white
        RGBA(hex: 0x6E7681), // 8 bright black
        RGBA(hex: 0xFF7B72), // 9 bright red
        RGBA(hex: 0x56D364), // 10 bright green
        RGBA(hex: 0xE3B341), // 11 bright yellow
        RGBA(hex: 0x79C0FF), // 12 bright blue
        RGBA(hex: 0xD2A8FF), // 13 bright magenta
        RGBA(hex: 0x56D4DD), // 14 bright cyan
        RGBA(hex: 0xF0F6FC), // 15 bright white
    ]

    private static func resolve256(_ idx: UInt8) -> RGBA {
        if idx < 16 {
            return ansi16Palette[Int(idx)]
        }
        if idx < 232 {
            let n = Int(idx) - 16
            let bIdx = n % 6
            let gIdx = (n / 6) % 6
            let rIdx = n / 36
            let levels: [Double] = [0, 95, 135, 175, 215, 255]
            return RGBA(r: levels[rIdx] / 255.0, g: levels[gIdx] / 255.0, b: levels[bIdx] / 255.0)
        }
        let gray = Double(8 + (Int(idx) - 232) * 10) / 255.0
        return RGBA(r: gray, g: gray, b: gray)
    }
}

public struct CellAttributes: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let bold          = CellAttributes(rawValue: 1 << 0)
    public static let dim           = CellAttributes(rawValue: 1 << 1)
    public static let italic        = CellAttributes(rawValue: 1 << 2)
    public static let underline     = CellAttributes(rawValue: 1 << 3)
    public static let inverse       = CellAttributes(rawValue: 1 << 4)
    public static let strikethrough = CellAttributes(rawValue: 1 << 5)
}

public struct TerminalCell: Equatable, Sendable {
    public var character: Character
    /// 1 = standard cell, 2 = leading wide cell (CJK/Emoji), 0 = trailing spacer cell
    public var width: UInt8
    public var fg: TerminalColor
    public var bg: TerminalColor
    public var attributes: CellAttributes
    /// Marks the cell at the end of a row that continues on the next visual row.
    public var isSoftWrapEnd: Bool

    public init(
        character: Character = " ",
        width: UInt8 = 1,
        fg: TerminalColor = .defaultForeground,
        bg: TerminalColor = .defaultBackground,
        attributes: CellAttributes = [],
        isSoftWrapEnd: Bool = false
    ) {
        self.character = character
        self.width = width
        self.fg = fg
        self.bg = bg
        self.attributes = attributes
        self.isSoftWrapEnd = isSoftWrapEnd
    }

    public static let blank = TerminalCell()
}
