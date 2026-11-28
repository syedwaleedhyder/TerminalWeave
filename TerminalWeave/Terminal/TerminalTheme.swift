import AppKit
import SwiftTerm

/// Light and dark ANSI palettes that follow the system appearance.
enum TerminalTheme {
    struct Palette {
        let foreground: NSColor
        let background: NSColor
        let caret: NSColor
        let selection: NSColor
        let ansi: [UInt32]   // 16 colors, 0xRRGGBB
    }

    static let dark = Palette(
        foreground: NSColor(hex: 0xD8DEE9),
        background: NSColor(hex: 0x1C1E24),
        caret: NSColor(hex: 0x7AA2F7),
        selection: NSColor(hex: 0x3A4458),
        ansi: [0x2E3440, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xD8DEE9,
               0x5C6370, 0xFF7A85, 0xB5E890, 0xFFD68A, 0x82C4FF, 0xDA9CF0, 0x7FD3DE, 0xFFFFFF])

    static let light = Palette(
        foreground: NSColor(hex: 0x24292F),
        background: NSColor(hex: 0xFBFBFC),
        caret: NSColor(hex: 0x0969DA),
        selection: NSColor(hex: 0xC8DDF7),
        ansi: [0x24292F, 0xCF222E, 0x116329, 0x7D4E00, 0x0550AE, 0x8250DF, 0x1B7C83, 0x6E7781,
               0x57606A, 0xA40E26, 0x1A7F37, 0x953800, 0x0969DA, 0xA475F9, 0x3192AA, 0x8C959F])

    static func palette(for appearance: NSAppearance) -> Palette {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }

    @MainActor
    static func apply(to view: TerminalView, appearance: NSAppearance) {
        let p = palette(for: appearance)
        view.installColors(p.ansi.map { hex in
            SwiftTerm.Color(red: UInt16((hex >> 16) & 0xFF) * 257,
                            green: UInt16((hex >> 8) & 0xFF) * 257,
                            blue: UInt16(hex & 0xFF) * 257)
        })
        view.nativeForegroundColor = p.foreground
        view.nativeBackgroundColor = p.background
        view.caretColor = p.caret
        view.selectedTextBackgroundColor = p.selection
        view.layer?.backgroundColor = p.background.cgColor
    }

    static func font(name: String, size: Double) -> NSFont {
        let size = CGFloat(min(max(size, 8), 36))
        if !name.isEmpty, let font = NSFont(name: name, size: size) { return font }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
