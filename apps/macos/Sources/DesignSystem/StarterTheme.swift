import SwiftUI

enum StarterTheme {
    static let background = Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255)
    static let foreground = Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255)
    static let violet = Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255)
    static let indigo = Color(red: 79 / 255, green: 70 / 255, blue: 229 / 255)
    static let cardBackground = Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
    static let mutedText = Color.white.opacity(0.42)
    static let subtleText = Color.white.opacity(0.44)
    static let cardBorder = Color.white.opacity(0.08)
    static let purpleSoft = Color(red: 196 / 255, green: 181 / 255, blue: 253 / 255)
    static let errorText = Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255)
    static let errorBorder = Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.3)
    static let errorBackground = Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255).opacity(0.09)

    /// Logo glide from the center to the top.
    static let logoMove = Animation.smooth(duration: 0.9)
    /// Title and subtitle appear in place.
    static let textFade = Animation.easeOut(duration: 0.55).delay(0.32)
    /// Space list appears after the logo has settled.
    static let contentFade = Animation.easeOut(duration: 0.65).delay(0.42)

    /// Staggered project cards on the projects page.
    static func projectsCardReveal(index: Int) -> Animation {
        let capped = min(index, 14)
        return .spring(response: 0.52, dampingFraction: 0.86)
            .delay(Double(capped) * 0.04)
    }

    static let brandTopInset: CGFloat = 56
    static let brandLogoRevealedSize: CGFloat = 68
    static let brandLogoIntroSize: CGFloat = 104
    static let brandGap: CGFloat = 10
}
