import AppKit

enum Theme {
    static let canvas = NSColor(srgbRed: 0.043, green: 0.045, blue: 0.055, alpha: 1)
    static let gridDot = NSColor(white: 1, alpha: 0.08)
    static let tile = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: 1)
    static let tileHeader = NSColor(srgbRed: 0.11, green: 0.115, blue: 0.137, alpha: 1)
    static let tileBorder = NSColor(white: 1, alpha: 0.10)
    static let terminalText = NSColor(white: 0.9, alpha: 1)
    /// Claude's coral, used for the focused tile.
    static let accent = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    static let working = NSColor(srgbRed: 0.37, green: 0.6, blue: 1.0, alpha: 1)
    static let needsYou = NSColor(srgbRed: 0.98, green: 0.7, blue: 0.22, alpha: 1)
    static let done = NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 1)
    static let idle = NSColor(white: 0.6, alpha: 1)
    static let paused = NSColor(srgbRed: 0.68, green: 0.56, blue: 1.0, alpha: 1)
    static let exited = NSColor(white: 0.38, alpha: 1)

    private static let teamColors: [NSColor] = [
        accent,
        NSColor(srgbRed: 0.37, green: 0.6, blue: 1.0, alpha: 1),
        NSColor(srgbRed: 0.3, green: 0.78, blue: 0.55, alpha: 1),
        NSColor(srgbRed: 0.74, green: 0.5, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.96, green: 0.72, blue: 0.25, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.45, blue: 0.68, alpha: 1),
        NSColor(srgbRed: 0.3, green: 0.8, blue: 0.85, alpha: 1),
    ]

    static var teamColorCount: Int { teamColors.count }

    static func teamColor(_ index: Int) -> NSColor { teamColors[abs(index) % teamColors.count] }
}
