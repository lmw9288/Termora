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
        .solarizedDark,
        .rosePine,
        .everforestDark,
        .monokaiPro,
        .solarizedLight,
        .catppuccinLatte,
        .rosePineDawn,
        .gruvboxLight,
        .nordLight
    ]

    public static var darkThemes: [TerminalTheme] {
        builtInThemes.filter(\.isDark)
    }

    public static var lightThemes: [TerminalTheme] {
        builtInThemes.filter { !$0.isDark }
    }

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

    public static let solarizedDark = TerminalTheme(
        id: "solarized-dark",
        name: "Solarized Dark",
        isDark: true,
        background: .init(hex: 0x002B36),
        surface: .init(hex: 0x073642),
        foreground: .init(hex: 0x839496),
        cursor: .init(hex: 0x268BD2),
        accent: .init(hex: 0x268BD2),
        selection: .init(hex: 0x586E75, alpha: 0.45),
        ansi16: [
            .init(hex: 0x073642), .init(hex: 0xDC322F), .init(hex: 0x859900), .init(hex: 0xB58900),
            .init(hex: 0x268BD2), .init(hex: 0xD33682), .init(hex: 0x2AA198), .init(hex: 0x93A1A1),
            .init(hex: 0x586E75), .init(hex: 0xCB4B16), .init(hex: 0x859900), .init(hex: 0xB58900),
            .init(hex: 0x268BD2), .init(hex: 0x6C71C4), .init(hex: 0x2AA198), .init(hex: 0xFDF6E3)
        ]
    )

    public static let rosePine = TerminalTheme(
        id: "rose-pine",
        name: "Rosé Pine",
        isDark: true,
        background: .init(hex: 0x191724),
        surface: .init(hex: 0x1F1D2E),
        foreground: .init(hex: 0xE0DEF4),
        cursor: .init(hex: 0xE0DEF4),
        accent: .init(hex: 0xC4A7E7),
        selection: .init(hex: 0x403D52, alpha: 0.62),
        ansi16: [
            .init(hex: 0x26233A), .init(hex: 0xEB6F92), .init(hex: 0x31748F), .init(hex: 0xF6C177),
            .init(hex: 0x9CCFD8), .init(hex: 0xC4A7E7), .init(hex: 0xEBBCBA), .init(hex: 0xE0DEF4),
            .init(hex: 0x6E6A86), .init(hex: 0xEB6F92), .init(hex: 0x31748F), .init(hex: 0xF6C177),
            .init(hex: 0x9CCFD8), .init(hex: 0xC4A7E7), .init(hex: 0xEBBCBA), .init(hex: 0xE0DEF4)
        ]
    )

    public static let everforestDark = TerminalTheme(
        id: "everforest-dark",
        name: "Everforest Dark",
        isDark: true,
        background: .init(hex: 0x2D353B),
        surface: .init(hex: 0x343F44),
        foreground: .init(hex: 0xD3C6AA),
        cursor: .init(hex: 0xA7C080),
        accent: .init(hex: 0xA7C080),
        selection: .init(hex: 0x543A48, alpha: 0.62),
        ansi16: [
            .init(hex: 0x343F44), .init(hex: 0xE67E80), .init(hex: 0xA7C080), .init(hex: 0xDBBC7F),
            .init(hex: 0x7FBBB3), .init(hex: 0xD699B6), .init(hex: 0x83C092), .init(hex: 0xD3C6AA),
            .init(hex: 0x7A8478), .init(hex: 0xE67E80), .init(hex: 0xA7C080), .init(hex: 0xDBBC7F),
            .init(hex: 0x7FBBB3), .init(hex: 0xD699B6), .init(hex: 0x83C092), .init(hex: 0xFDF6E3)
        ]
    )

    public static let monokaiPro = TerminalTheme(
        id: "monokai-pro",
        name: "Monokai Pro",
        isDark: true,
        background: .init(hex: 0x2D2A2E),
        surface: .init(hex: 0x403E41),
        foreground: .init(hex: 0xFCFCFA),
        cursor: .init(hex: 0xFFD866),
        accent: .init(hex: 0xFFD866),
        selection: .init(hex: 0x5B595C, alpha: 0.62),
        ansi16: [
            .init(hex: 0x403E41), .init(hex: 0xFF6188), .init(hex: 0xA9DC76), .init(hex: 0xFFD866),
            .init(hex: 0x78DCE8), .init(hex: 0xAB9DF2), .init(hex: 0x78DCE8), .init(hex: 0xFCFCFA),
            .init(hex: 0x727072), .init(hex: 0xFF6188), .init(hex: 0xA9DC76), .init(hex: 0xFFD866),
            .init(hex: 0x78DCE8), .init(hex: 0xAB9DF2), .init(hex: 0x78DCE8), .init(hex: 0xFFFFFF)
        ]
    )

    public static let catppuccinLatte = TerminalTheme(
        id: "catppuccin-latte",
        name: "Catppuccin Latte",
        isDark: false,
        background: .init(hex: 0xEFF1F5),
        surface: .init(hex: 0xE6E9EF),
        foreground: .init(hex: 0x4C4F69),
        cursor: .init(hex: 0x1E66F5),
        accent: .init(hex: 0x1E66F5),
        selection: .init(hex: 0xBCC0CC, alpha: 0.48),
        ansi16: [
            .init(hex: 0x5C5F77), .init(hex: 0xD20F39), .init(hex: 0x40A02B), .init(hex: 0xDF8E1D),
            .init(hex: 0x1E66F5), .init(hex: 0xEA76CB), .init(hex: 0x179299), .init(hex: 0xACB0BE),
            .init(hex: 0x6C6F85), .init(hex: 0xD20F39), .init(hex: 0x40A02B), .init(hex: 0xDF8E1D),
            .init(hex: 0x1E66F5), .init(hex: 0xEA76CB), .init(hex: 0x179299), .init(hex: 0x4C4F69)
        ]
    )

    public static let rosePineDawn = TerminalTheme(
        id: "rose-pine-dawn",
        name: "Rosé Pine Dawn",
        isDark: false,
        background: .init(hex: 0xFAF4ED),
        surface: .init(hex: 0xF2E9E1),
        foreground: .init(hex: 0x575279),
        cursor: .init(hex: 0x907AA9),
        accent: .init(hex: 0x907AA9),
        selection: .init(hex: 0xCECACD, alpha: 0.5),
        ansi16: [
            .init(hex: 0x575279), .init(hex: 0xB4637A), .init(hex: 0x286983), .init(hex: 0xEA9D34),
            .init(hex: 0x56949F), .init(hex: 0x907AA9), .init(hex: 0xD7827E), .init(hex: 0xF2E9E1),
            .init(hex: 0x797593), .init(hex: 0xB4637A), .init(hex: 0x286983), .init(hex: 0xEA9D34),
            .init(hex: 0x56949F), .init(hex: 0x907AA9), .init(hex: 0xD7827E), .init(hex: 0x575279)
        ]
    )

    public static let gruvboxLight = TerminalTheme(
        id: "gruvbox-light",
        name: "Gruvbox Light",
        isDark: false,
        background: .init(hex: 0xFBF1C7),
        surface: .init(hex: 0xF2E5BC),
        foreground: .init(hex: 0x3C3836),
        cursor: .init(hex: 0x076678),
        accent: .init(hex: 0x076678),
        selection: .init(hex: 0xD5C4A1, alpha: 0.55),
        ansi16: [
            .init(hex: 0x3C3836), .init(hex: 0xCC241D), .init(hex: 0x98971A), .init(hex: 0xD79921),
            .init(hex: 0x458588), .init(hex: 0xB16286), .init(hex: 0x689D6A), .init(hex: 0x7C6F64),
            .init(hex: 0x928374), .init(hex: 0x9D0006), .init(hex: 0x79740E), .init(hex: 0xB57614),
            .init(hex: 0x076678), .init(hex: 0x8F3F71), .init(hex: 0x427B58), .init(hex: 0xFBF1C7)
        ]
    )

    public static let nordLight = TerminalTheme(
        id: "nord-light",
        name: "Nord Light",
        isDark: false,
        background: .init(hex: 0xECEFF4),
        surface: .init(hex: 0xE5E9F0),
        foreground: .init(hex: 0x2E3440),
        cursor: .init(hex: 0x5E81AC),
        accent: .init(hex: 0x5E81AC),
        selection: .init(hex: 0xD8DEE9, alpha: 0.72),
        ansi16: [
            .init(hex: 0x3B4252), .init(hex: 0xBF616A), .init(hex: 0xA3BE8C), .init(hex: 0xEBCB8B),
            .init(hex: 0x5E81AC), .init(hex: 0xB48EAD), .init(hex: 0x88C0D0), .init(hex: 0x2E3440),
            .init(hex: 0x4C566A), .init(hex: 0xBF616A), .init(hex: 0x8FBCBB), .init(hex: 0xD08770),
            .init(hex: 0x81A1C1), .init(hex: 0xB48EAD), .init(hex: 0x8FBCBB), .init(hex: 0xECEFF4)
        ]
    )
}
