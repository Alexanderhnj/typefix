import SwiftUI

/// Typefix's look, in one place. Two groups of colours that never mix:
///
/// - `Brand` is the coral of the icon. It is for the app itself: the mark, buttons, switches, the chosen tab.
/// - `Mark` is what Typefix says about a word: fixed, a typo, a wrong word, grammar. Nothing around a word is
///   ever coral, because coral next to a red wave would read as one more error.
enum Brand {
    /// The icon's gradient. Only behind the white mark, never behind text.
    static let top = Color(red: 1, green: 0.478, blue: 0.361)      // #FF7A5C
    static let bottom = Color(red: 0.914, green: 0.188, blue: 0.122)  // #E9301F
    /// Coral for symbols and small shapes on the window's own background.
    static let coral = Color(nsColor: NSColor(named: "BrandCoral") ?? .controlAccentColor)
}

/// The colours of the marks under words. Each has a light, a dark and an Increase Contrast version.
enum Mark {
    static let nsFixed = NSColor(named: "MarkFixed") ?? .systemBlue
    static let nsTypo = NSColor(named: "MarkTypo") ?? .systemRed
    static let nsWrongWord = NSColor.systemOrange
    static let nsGrammar = NSColor(named: "MarkGrammar") ?? .systemYellow

    static let fixed = Color(nsColor: nsFixed)
    static let typo = Color(nsColor: nsTypo)
    static let wrongWord = Color(nsColor: nsWrongWord)
    static let grammar = Color(nsColor: nsGrammar)
    /// Behind white text: the word Typefix would put in.
    static let fixedFill = Color(nsColor: NSColor(named: "MarkFixedFill") ?? .systemBlue)
}

extension NSColor {
    /// A layer keeps one fixed colour, so this picks the light, dark or high contrast version `window` uses now.
    func layerColor(_ alpha: CGFloat = 1, in window: NSWindow) -> CGColor {
        var color = withAlphaComponent(alpha).cgColor
        window.effectiveAppearance.performAsCurrentDrawingAppearance { color = withAlphaComponent(alpha).cgColor }
        return color
    }
}

/// The squiggle under a typo that ends in a tick, from the app icon. Stroke it with a round line of
/// `TypefixMark.weight` times its width.
struct TypefixMark: Shape {
    static let weight: CGFloat = 44 / 366
    static let ratio: CGFloat = 366 / 195

    func path(in rect: CGRect) -> Path {
        // the icon's own drawing, in its 512 pt grid
        var p = Path()
        p.move(to: CGPoint(x: 72, y: 292))
        p.addCurve(to: CGPoint(x: 138, y: 292), control1: CGPoint(x: 92, y: 236), control2: CGPoint(x: 118, y: 236))
        p.addCurve(to: CGPoint(x: 204, y: 292), control1: CGPoint(x: 158, y: 348), control2: CGPoint(x: 184, y: 348))
        p.addCurve(to: CGPoint(x: 268, y: 292), control1: CGPoint(x: 224, y: 236), control2: CGPoint(x: 250, y: 236))
        p.addLine(to: CGPoint(x: 300, y: 356))
        p.addQuadCurve(to: CGPoint(x: 326, y: 356), control: CGPoint(x: 312, y: 378))
        p.addLine(to: CGPoint(x: 438, y: 168))
        let s = rect.width / 366
        return p.applying(CGAffineTransform(translationX: -255, y: -267.5)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
    }
}

/// The mark as a small symbol, for places that would otherwise use an SF Symbol. Takes the foreground style.
struct MarkSymbol: View {
    var width: CGFloat = 15
    var body: some View {
        let line = width * TypefixMark.weight * 1.15  // a touch heavier than in the icon, so it holds up small
        TypefixMark()
            .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            .frame(width: width - line, height: (width - line) / TypefixMark.ratio)
            .padding(line / 2)
            .accessibilityHidden(true)
    }
}

/// The app icon, drawn: used in the menu, the welcome window and About.
struct AppGlyph: View {
    var size: CGFloat = 34

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Brand.top, Brand.bottom], startPoint: .top, endPoint: .bottom))
            // the soft light at the top
            Ellipse()
                .fill(.white.opacity(0.2))
                .frame(width: size * 1.29, height: size * 0.74)
                .blur(radius: size * 0.078)
                .offset(y: -size * 0.56)
            TypefixMark()
                .stroke(.white, style: StrokeStyle(lineWidth: size * 44 / 512, lineCap: .round, lineJoin: .round))
                .frame(width: size * 366 / 512, height: size * 195 / 512)
                .shadow(color: .black.opacity(0.28), radius: size * 0.023, y: size * 0.023)
                .offset(x: -size / 512, y: size * 11.5 / 512)
        }
        .frame(width: size, height: size)
        .clipShape(tile)
        .overlay {
            // the thin glass edge
            tile.strokeBorder(LinearGradient(stops: [
                .init(color: .white.opacity(0.75), location: 0), .init(color: .white.opacity(0.12), location: 0.3),
                .init(color: .white.opacity(0.05), location: 0.75), .init(color: .white.opacity(0.35), location: 1),
            ], startPoint: .top, endPoint: .bottom), lineWidth: max(0.5, size * 6 / 512))
        }
        .shadow(color: .black.opacity(0.18), radius: size * 0.06, y: size * 0.03)
        .accessibilityHidden(true)
    }
}

/// A plain window with a little of the icon's coral light at the top. It does not move.
struct BrandBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(alignment: .top) {
                LinearGradient(colors: [Brand.top.opacity(scheme == .dark ? 0.24 : 0.28), Brand.top.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 380)
            }
            .ignoresSafeArea()
    }
}
