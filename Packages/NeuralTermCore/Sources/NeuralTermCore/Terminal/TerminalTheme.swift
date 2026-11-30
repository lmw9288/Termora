import Foundation

public struct TerminalTheme: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let isDark: Bool
    public let background: TerminalColor.RGBA
    public let surface: TerminalColor.RGBA
    public let foreground: TerminalColor.RGBA
    public let cursor: TerminalColor.RGBA
    public let accent: TerminalColor.RGBA
    public let selection: TerminalColor.RGBA
    public let ansi16: [TerminalColor.RGBA]

    public init(
        id: String,
        name: String,
        isDark: Bool = true,
        background: TerminalColor.RGBA,
        surface: TerminalColor.RGBA,
        foreground: TerminalColor.RGBA,
        cursor: TerminalColor.RGBA,
        accent: TerminalColor.RGBA,
        selection: TerminalColor.RGBA,
        ansi16: [TerminalColor.RGBA]
    ) {
        self.id = id
        self.name = name
        self.isDark = isDark
        self.background = background
        self.surface = surface
        self.foreground = foreground
        self.cursor = cursor
        self.accent = accent
        self.selection = selection
        self.ansi16 = ansi16
    }

    public static func theme(withID id: String) -> TerminalTheme {
        builtInThemes.first(where: { $0.id == id }) ?? .githubDark
    }

    public static let builtInThemes: [TerminalTheme] = [
        .githubDark,
        .tokyoNight,
        .catppuccinMocha,
        .dracula,
        .oneDark,
        .nord,
        .gruvboxDark,
        .solarizedLight
    ]

    public static let githubDark = TerminalTheme(
        id: "github-dark",
        name: "GitHub Dark",
        isDark: true,
        background: .init(hex: 0x0D1117),
        surface: .init(hex: 0x161B22),
        foreground: .init(hex: 0xE6EDF3),
        cursor: .init(hex: 0x58A6FF),
        accent: .init(hex: 0x58A6FF),
        selection: .init(hex: 0x264F78, alpha: 0.55),
        ansi16: [
            .init(hex: 0x1E222A), .init(hex: 0xF85149), .init(hex: 0x3FB950), .init(hex: 0xD29922),
            .init(hex: 0x58A6FF), .init(hex: 0xBC8CFF), .init(hex: 0x39C5CF), .init(hex: 0xB1BAC4),
            .init(hex: 0x6E7681), .init(hex: 0xFF7B72), .init(hex: 0x56D364), .init(hex: 0xE3B341),
            .init(hex: 0x79C0FF), .init(hex: 0xD2A8FF), .init(hex: 0x56D4DD), .init(hex: 0xF0F6FC)
        ]
    )

    public static let tokyoNight = TerminalTheme(
        id: "tokyo-night",
        name: "Tokyo Night",
        isDark: true,
        background: .init(hex: 0x1A1B26),
        surface: .init(hex: 0x24283B),
        foreground: .init(hex: 0xC0CAF5),
        cursor: .init(hex: 0x7AA2F7),
        accent: .init(hex: 0x7AA2F7),
        selection: .init(hex: 0x33467C, alpha: 0.60),
        ansi16: [
            .init(hex: 0x15161E), .init(hex: 0xF7768E), .init(hex: 0x9ECE6A), .init(hex: 0xE0AF68),
            .init(hex: 0x7AA2F7), .init(hex: 0xBB9AF7), .init(hex: 0x7DCFFF), .init(hex: 0xA9B1D6),
            .init(hex: 0x414868), .init(hex: 0xF7768E), .init(hex: 0x9ECE6A), .init(hex: 0xE0AF68),
            .init(hex: 0x7AA2F7), .init(hex: 0xBB9AF7), .init(hex: 0x7DCFFF), .init(hex: 0xC0CAF5)
        ]
    )

    public static let catppuccinMocha = TerminalTheme(
        id: "catppuccin-mocha",
        name: "Catppuccin Mocha",
        isDark: true,
        background: .init(hex: 0x1E1E2E),
        surface: .init(hex: 0x313244),
        foreground: .init(hex: 0xCDD6F4),
        cursor: .init(hex: 0xF5E0DC),
        accent: .init(hex: 0x89B4FA),
        selection: .init(hex: 0x45475A, alpha: 0.65),
        ansi16: [
            .init(hex: 0x45475A), .init(hex: 0xF38BA8), .init(hex: 0xA6E3A1), .init(hex: 0xF9E2AF),
            .init(hex: 0x89B4FA), .init(hex: 0xF5C2E7), .init(hex: 0x94E2D5), .init(hex: 0xBAC2DE),
            .init(hex: 0x585B70), .init(hex: 0xF38BA8), .init(hex: 0xA6E3A1), .init(hex: 0xF9E2AF),
            .init(hex: 0x89B4FA), .init(hex: 0xF5C2E7), .init(hex: 0x94E2D5), .init(hex: 0xA6ADC8)
        ]
    )

    public static let dracula = TerminalTheme(
        id: "dracula",
        name: "Dracula",
        isDark: true,
        background: .init(hex: 0x282A36),
        surface: .init(hex: 0x343746),
        foreground: .init(hex: 0xF8F8F2),
        cursor: .init(hex: 0xBD93F9),
        accent: .init(hex: 0xBD93F9),
        selection: .init(hex: 0x44475A, alpha: 0.70),
        ansi16: [
            .init(hex: 0x21222C), .init(hex: 0xFF5555), .init(hex: 0x50FA7B), .init(hex: 0xF1FA8C),
            .init(hex: 0xBD93F9), .init(hex: 0xFF79C6), .init(hex: 0x8BE9FD), .init(hex: 0xF8F8F2),
            .init(hex: 0x6272A4), .init(hex: 0xFF6E6E), .init(hex: 0x69FF94), .init(hex: 0xFFFFA5),
            .init(hex: 0xD6ACFF), .init(hex: 0xFF92DF), .init(hex: 0xA4FFFF), .init(hex: 0xFFFFFF)
        ]
    )

    public static let oneDark = TerminalTheme(
        id: "one-dark",
        name: "One Dark",
        isDark: true,
        background: .init(hex: 0x282C34),
        surface: .init(hex: 0x21252B),
        foreground: .init(hex: 0xABB2BF),
        cursor: .init(hex: 0x528BFF),
        accent: .init(hex: 0x61AFEF),
        selection: .init(hex: 0x3E4451, alpha: 0.65),
        ansi16: [
            .init(hex: 0x282C34), .init(hex: 0xE06C75), .init(hex: 0x98C379), .init(hex: 0xE5C07B),
            .init(hex: 0x61AFEF), .init(hex: 0xC678DD), .init(hex: 0x56B6C2), .init(hex: 0xABB2BF),
            .init(hex: 0x5C6370), .init(hex: 0xE06C75), .init(hex: 0x98C379), .init(hex: 0xE5C07B),
            .init(hex: 0x61AFEF), .init(hex: 0xC678DD), .init(hex: 0x56B6C2), .init(hex: 0xFFFFFF)
        ]
    )

    public static let nord = TerminalTheme(
        id: "nord",
        name: "Nord",
        isDark: true,
        background: .init(hex: 0x2E3440),
        surface: .init(hex: 0x3B4252),
        foreground: .init(hex: 0xD8DEE9),
        cursor: .init(hex: 0x88C0D0),
        accent: .init(hex: 0x88C0D0),
        selection: .init(hex: 0x4C566A, alpha: 0.65),
        ansi16: [
            .init(hex: 0x3B4252), .init(hex: 0xBF616A), .init(hex: 0xA3BE8C), .init(hex: 0xEBCB8B),
            .init(hex: 0x81A1C1), .init(hex: 0xB48EAD), .init(hex: 0x88C0D0), .init(hex: 0xE5E9F0),
            .init(hex: 0x4C566A), .init(hex: 0xBF616A), .init(hex: 0xA3BE8C), .init(hex: 0xEBCB8B),
            .init(hex: 0x81A1C1), .init(hex: 0xB48EAD), .init(hex: 0x8FBCBB), .init(hex: 0xECEFF4)
        ]
    )

    public static let gruvboxDark = TerminalTheme(
        id: "gruvbox-dark",
        name: "Gruvbox Dark",
        isDark: true,
        background: .init(hex: 0x282828),
        surface: .init(hex: 0x3C3836),
        foreground: .init(hex: 0xEBDBB2),
        cursor: .init(hex: 0xFABD2F),
        accent: .init(hex: 0xFE8019),
        selection: .init(hex: 0x504945, alpha: 0.70),
        ansi16: [
            .init(hex: 0x282828), .init(hex: 0xCC241D), .init(hex: 0x98971A), .init(hex: 0xD79921),
            .init(hex: 0x458588), .init(hex: 0xB16286), .init(hex: 0x689D6A), .init(hex: 0xA89984),
            .init(hex: 0x928374), .init(hex: 0xFB4934), .init(hex: 0xB8BB26), .init(hex: 0xFABD2F),
            .init(hex: 0x83A598), .init(hex: 0xD3869B), .init(hex: 0x8EC07C), .init(hex: 0xEBDBB2)
        ]
    )

    public static let solarizedLight = TerminalTheme(
        id: "solarized-light",
        name: "Solarized Light",
        isDark: false,
        background: .init(hex: 0xFDF6E3),
        surface: .init(hex: 0xEEE8D5),
        foreground: .init(hex: 0x586E75),
        cursor: .init(hex: 0x268BD2),
        accent: .init(hex: 0x268BD2),
        selection: .init(hex: 0x93A1A1, alpha: 0.35),
        ansi16: [
            .init(hex: 0x073642), .init(hex: 0xDC322F), .init(hex: 0x859900), .init(hex: 0xB58900),
            .init(hex: 0x268BD2), .init(hex: 0xD33682), .init(hex: 0x2AA198), .init(hex: 0xEEE8D5),
            .init(hex: 0x002B36), .init(hex: 0xCB4B16), .init(hex: 0x586E75), .init(hex: 0x657B83),
            .init(hex: 0x839496), .init(hex: 0x6C71C4), .init(hex: 0x93A1A1), .init(hex: 0xFDF6E3)
        ]
    )
}
