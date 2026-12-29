import SwiftUI

enum SidekickStyle {
    static let ink = Color(red: 0.20, green: 0.24, blue: 0.53)
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.72, green: 0.78, blue: 1, alpha: 1)
            : UIColor(red: 0.20, green: 0.24, blue: 0.53, alpha: 1)
    })
    static let paper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.038, green: 0.046, blue: 0.074, alpha: 1)
            : UIColor(red: 0.982, green: 0.986, blue: 0.996, alpha: 1)
    })
    static let editor = Color(red: 0.075, green: 0.088, blue: 0.126)
    static let readingWidth: CGFloat = 680
}

struct DockletMark: View {
    var size: CGFloat = 28

    var body: some View {
        Image("DockletMark")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

extension SidekickStyle {
    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.091, green: 0.102, blue: 0.149, alpha: 1)
            : .white
    })
    static let sidebar = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.028, green: 0.034, blue: 0.058, alpha: 1)
            : UIColor(red: 0.957, green: 0.965, blue: 0.985, alpha: 1)
    })
    static let approval = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.77, blue: 0.37, alpha: 1)
            : UIColor(red: 0.54, green: 0.29, blue: 0.01, alpha: 1)
    })
    static let action = LinearGradient(colors: [Color(red: 0.27, green: 0.31, blue: 0.79),
                                                 Color(red: 0.36, green: 0.24, blue: 0.72)],
                                       startPoint: .leading, endPoint: .trailing)
    static let rule = Color.primary.opacity(0.085)
    static let prompt = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.165, green: 0.19, blue: 0.282, alpha: 1)
            : UIColor(red: 0.902, green: 0.925, blue: 0.991, alpha: 1)
    })
}

struct ComposerSurface: ViewModifier {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let strong = contrast == .increased
        let idle = Color.primary.opacity(strong ? 0.5 : scheme == .dark ? 0.15 : 0.10)
        let active = SidekickStyle.accent.opacity(strong ? 1 : 0.65)
        content
            .background {
                outline.fill(SidekickStyle.surface)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.20 : 0.065), radius: 9, y: 3)
            }
            .overlay {
                outline.strokeBorder(focused ? active : idle, lineWidth: focused ? 2 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
                    .allowsHitTesting(false)
            }
    }
}

struct SessionIcon: View {
    let symbol: String
    var highlighted = false
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(highlighted ? .white : SidekickStyle.accent)
            .frame(width: 36, height: 36)
            .background(highlighted ? SidekickStyle.ink : SidekickStyle.accent.opacity(0.095),
                        in: .rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}
