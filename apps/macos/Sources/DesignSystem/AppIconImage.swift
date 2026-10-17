import AppKit
import SwiftUI

enum AppIconImage {
    static var url: URL? {
#if SWIFT_PACKAGE
        if let url = AppResourceBundle.bundle.url(forResource: "app-icon", withExtension: "png") {
            return url
        }
#endif
        return Bundle.main.url(forResource: "app-icon", withExtension: "png")
    }

    static var nsImage: NSImage? {
        guard let url else { return nil }
        return NSImage(contentsOf: url)
    }
}

struct AppIconView: View {
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let nsImage = AppIconImage.nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "hammer.fill")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(StarterTheme.violet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StarterTheme.cardBackground)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: StarterTheme.indigo.opacity(0.3), radius: 35, y: 28)
        .shadow(color: StarterTheme.violet.opacity(0.3), radius: 15, y: 10)
    }
}
