import SwiftUI

/// iT CAF brand palette (from app/web/brand/itcaf-colors.css).
enum Theme {
    static let graphite = Color(hex: 0x0E1113)
    static let slate = Color(hex: 0x1A2024)
    static let line = Color(hex: 0x2C343A)
    static let amber = Color(hex: 0xE8A33D)
    static let verdigris = Color(hex: 0x5FB3A1)
    static let copper = Color(hex: 0xDB8556)
    static let bone = Color(hex: 0xEDE8DF)
    static let fog = Color(hex: 0x8A9399)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

extension View {
    func cafCard() -> some View {
        self
            .background(Theme.slate)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}
