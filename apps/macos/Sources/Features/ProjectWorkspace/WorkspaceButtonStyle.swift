import AppKit
import SwiftUI

struct WorkspaceButtonStyle: ButtonStyle {
    var minimumSize: CGFloat = 34
    var cornerRadius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: minimumSize, minHeight: minimumSize)
            .workspaceButtonFeedback(isPressed: configuration.isPressed, cornerRadius: cornerRadius)
    }
}

extension View {
    func workspaceButtonFeedback(isPressed: Bool = false, cornerRadius: CGFloat = 7) -> some View {
        modifier(WorkspaceButtonFeedback(isPressed: isPressed, cornerRadius: cornerRadius))
    }
}

private struct WorkspaceButtonFeedback: ViewModifier {
    let isPressed: Bool
    let cornerRadius: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let button = content
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.white.opacity(feedbackOpacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onHover { isHovering = $0 }

        if #available(macOS 15.0, *) {
            button.pointerStyle(isEnabled ? .link : nil)
        } else {
            button.onContinuousHover { phase in
                switch phase {
                case .active where isEnabled:
                    NSCursor.pointingHand.set()
                case .active, .ended:
                    restoreCursor()
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled && isHovering { restoreCursor() }
            }
            .onDisappear {
                if isHovering { restoreCursor() }
            }
        }
    }

    private var feedbackOpacity: Double {
        guard isEnabled else { return 0 }
        if isPressed { return 0.19 }
        return isHovering ? 0.12 : 0
    }

    private func restoreCursor() {
        if NSCursor.current == NSCursor.pointingHand {
            NSCursor.arrow.set()
        }
    }
}
