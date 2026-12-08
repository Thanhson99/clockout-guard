import SwiftUI

enum PopoverTone {
    case secondary, working, success, warning, error
}

struct PopoverPalette {
    struct Token {
        let value: UInt32

        init(_ value: UInt32) { self.value = value }

        var color: Color { Color(.sRGB, red: channels[0], green: channels[1], blue: channels[2], opacity: 1) }

        func contrast(with surface: Token) -> Double {
            let values = [luminance, surface.luminance].sorted()
            return (values[1] + 0.05) / (values[0] + 0.05)
        }

        private var channels: [Double] { [16, 8, 0].map { Double((value >> $0) & 255) / 255 } }

        private var luminance: Double {
            let components = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
        }
    }

    let dark: Bool
    let increased: Bool

    private func token(_ light: UInt32, _ darkValue: UInt32) -> Token { Token(dark ? darkValue : light) }

    var background: Token { token(0xF3F6FC, 0x151C29) }
    var card: Token { token(0xFFFFFF, 0x202B3C) }
    var primary: Token { token(0x182336, 0xF5F8FC) }
    var secondary: Token { increased ? primary : token(0x425169, 0xC1CEE0) }
    var tertiary: Token { increased ? primary : token(0x52627A, 0xABBAD0) }
    var divider: Token { increased ? border : token(0xD5DFEC, 0x44546C) }
    var border: Token { increased ? primary : token(0x74839A, 0x8B9DB6) }
    var accent: Token { token(0x164FA7, 0x8EC5FF) }
    var accentText: Token { token(0xFFFFFF, 0x11243E) }
    var accentPressed: Token { token(0x134387, 0xADDBFF) }
    var pressedSurface: Token { token(0xE3EAF5, 0x2A394E) }
    var success: Token { token(0x136247, 0x8CE0BC) }
    var warning: Token { token(0x693C07, 0xFFD491) }
    var warningSurface: Token { token(0xFFF1D9, 0x35291E) }
    var warningBorder: Token { token(0x946119, 0xBA8842) }
    var error: Token { token(0x8C303C, 0xFFB6BC) }
    var disabledText: Token { token(0x4E5E73, 0xB1BDCF) }
    var disabledSurface: Token { token(0xE2E8F1, 0x2C394E) }

    func foreground(_ tone: PopoverTone) -> Token {
        switch tone {
        case .secondary: secondary
        case .working: accent
        case .success: success
        case .warning: warning
        case .error: error
        }
    }

    func meetsContrastTargets() -> Bool {
        let text: [(Token, Token)] = [
            (primary, background), (primary, card), (secondary, background), (secondary, card),
            (tertiary, background), (tertiary, card), (accent, background), (accent, card),
            (accentText, accent), (accentText, accentPressed), (primary, pressedSurface),
            (success, background), (success, card), (warning, card), (warning, warningSurface),
            (error, background), (error, card), (disabledText, disabledSurface)
        ]
        let boundaries: [(Token, Token)] = [
            (border, card), (border, background), (accent, background), (warningBorder, warningSurface)
        ]
        return text.allSatisfy { $0.contrast(with: $1) >= 4.5 }
            && boundaries.allSatisfy { $0.contrast(with: $1) >= 3 }
    }
}

struct PopoverButtonStyle: ButtonStyle {
    enum Role { case primary, secondary, quiet }

    let role: Role
    let palette: PopoverPalette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let fill = surface(pressed: configuration.isPressed)
        configuration.label
            .font(.callout.weight(role == .quiet ? .medium : .semibold))
            .foregroundStyle(foreground.color)
            .frame(maxWidth: .infinity, minHeight: role == .quiet ? 29 : 34)
            .padding(.horizontal, 7)
            .background {
                if let fill { shape.fill(fill.color) }
            }
            .overlay {
                if focused && enabled {
                    shape.strokeBorder(role == .primary ? palette.accentText.color : palette.accent.color,
                                       lineWidth: 2).padding(2)
                } else if role == .secondary && enabled {
                    shape.strokeBorder(palette.border.color)
                }
            }
            .contentShape(shape)
    }

    private var foreground: PopoverPalette.Token {
        if !enabled { return palette.disabledText }
        return role == .primary ? palette.accentText : palette.primary
    }

    private func surface(pressed: Bool) -> PopoverPalette.Token? {
        if !enabled { return palette.disabledSurface }
        if role == .primary { return pressed ? palette.accentPressed : palette.accent }
        if pressed { return palette.pressedSurface }
        return role == .secondary ? palette.card : nil
    }
}
