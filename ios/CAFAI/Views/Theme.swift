import SwiftUI
import UIKit

/// iT CAF palette, adaptive to light and dark mode.
enum Theme {
    static let graphite = Color(uiColor: .systemBackground)
    static let slate = Color(uiColor: .secondarySystemBackground)
    static let line = Color(uiColor: .separator)
    static let bone = Color(uiColor: .label)
    static let fog = Color(uiColor: .secondaryLabel)
    static let amber = Color(hex: 0xE8A33D)
    static let verdigris = Color(hex: 0x3FA08C)
    static let copper = Color(hex: 0xD9773F)
    static let userBubble = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.91, green: 0.64, blue: 0.24, alpha: 0.22)
                                       : UIColor(red: 0.91, green: 0.64, blue: 0.24, alpha: 0.16)
    })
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
    /// Content-layer card (not glass).
    func cafCard() -> some View {
        self
            .background(Theme.slate)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Liquid Glass on iOS 26+, translucent material before that. Use only for controls.
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .background(tint.map { $0.opacity(0.25) } ?? .clear, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        }
    }

    @available(iOS 26, *)
    private static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        return g.interactive(interactive)
    }

    /// Glass button style on iOS 26+, bordered fallback.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(iOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }
}

/// Groups glass controls so they blend (GlassEffectContainer on iOS 26+).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Soft branded backdrop for the chat canvas.
struct AppBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            RadialGradient(colors: [Theme.amber.opacity(scheme == .dark ? 0.16 : 0.12), .clear],
                           center: .topLeading, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Theme.verdigris.opacity(scheme == .dark ? 0.12 : 0.08), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 460)
        }
        .ignoresSafeArea()
    }
}
