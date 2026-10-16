import SwiftUI

struct PreviewComputerUseBox: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct PreviewComputerUseOverlayState: Equatable {
    enum Phase: Equatable {
        case running
        case done
    }

    enum CursorAction: Equatable {
        case move
        case click
        case type
        case idle
    }

    var phase: Phase = .running
    var message: String = "Computer use"
    var box: PreviewComputerUseBox?
    var viewport: CGSize?
    var success: Bool?
    var cursorAction: CursorAction = .idle
    var boxSync: Bool = false
    var cursorTick: Int = 0
}

struct WorkspaceComputerUseOverlay: View {
    let state: PreviewComputerUseOverlayState

    @State private var ripple = false
    @State private var pulse = false

    private var accent: Color {
        if state.phase == .done {
            return state.success == false
                ? Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255)
                : Color(red: 74 / 255, green: 222 / 255, blue: 128 / 255)
        }
        return Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255)
    }

    private var title: String {
        if state.phase == .done {
            return state.success == false ? "Computer use stopped" : "Computer use finished"
        }
        return "Computer use"
    }

    private var subtitle: String {
        let message = state.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if state.phase == .running, message.isEmpty || message == "Computer use" {
            return "Working in the preview"
        }
        return message
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let box = state.box, let viewport = state.viewport, viewport.width > 1, viewport.height > 1 {
                    target(box, viewport: viewport, in: geo.size)
                    cursor(box, viewport: viewport, in: geo.size)
                }
                badge
                    .padding(12)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(subtitle)")
        .onAppear {
            pulse = true
            replayClick()
        }
        .onChange(of: state.cursorTick) { _, _ in
            replayClick()
        }
    }

    private var badge: some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.35))
                    .frame(width: pulse ? 16 : 7, height: pulse ? 16 : 7)
                    .opacity(pulse ? 0 : 0.9)
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
            }
            .frame(width: 16, height: 16)
            .animation(state.phase == .running ? .easeOut(duration: 1.35).repeatForever(autoreverses: false) : .default, value: pulse)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 245 / 255, green: 243 / 255, blue: 255 / 255))
                Text(subtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(2)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background {
            Capsule(style: .continuous)
                .fill(Color(red: 15 / 255, green: 15 / 255, blue: 18 / 255).opacity(0.9))
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(accent.opacity(0.55), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.28), radius: 16, y: 8)
    }

    private func target(_ box: PreviewComputerUseBox, viewport: CGSize, in size: CGSize) -> some View {
        let frame = rect(for: box, viewport: viewport, in: size)
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(state.cursorAction == .type ? StarterTheme.purpleSoft : accent, lineWidth: 2)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(StarterTheme.violet.opacity(state.cursorAction == .type ? 0.14 : 0.08))
            }
            .frame(width: max(frame.width, 8), height: max(frame.height, 8))
            .overlay(alignment: .leading) {
                if state.cursorAction == .type {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color(red: 91 / 255, green: 33 / 255, blue: 182 / 255))
                        .frame(width: 2, height: max(8, frame.height * 0.55))
                        .padding(.leading, 8)
                        .opacity(pulse ? 1 : 0.15)
                        .animation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true), value: pulse)
                }
            }
            .position(x: frame.midX, y: frame.midY)
            .animation(state.boxSync ? nil : .easeOut(duration: 0.22), value: state.box)
    }

    private func cursor(_ box: PreviewComputerUseBox, viewport: CGSize, in size: CGSize) -> some View {
        let frame = rect(for: box, viewport: viewport, in: size)
        let point = CGPoint(
            x: frame.minX + frame.width / 2,
            y: frame.minY + min(frame.height * 0.62, max(frame.height - 4, 0))
        )
        return ZStack {
            if state.cursorAction == .click {
                Circle()
                    .strokeBorder(StarterTheme.violet.opacity(0.75), lineWidth: 2)
                    .frame(width: 16, height: 16)
                    .scaleEffect(ripple ? 2.4 : 0.4)
                    .opacity(ripple ? 0 : 0.9)
            }
            ComputerUseCursor()
                .frame(width: 22, height: 22)
                .scaleEffect(state.cursorAction == .click ? 0.92 : 1)
                .offset(state.cursorAction == .click ? CGSize(width: 1, height: 2) : .zero)
        }
        .position(x: point.x - 3, y: point.y - 2)
        .animation(state.boxSync ? nil : .easeOut(duration: 0.28), value: state.box)
        .animation(.easeOut(duration: 0.12), value: state.cursorAction)
    }

    private func rect(for box: PreviewComputerUseBox, viewport: CGSize, in size: CGSize) -> CGRect {
        CGRect(
            x: size.width * box.x / viewport.width,
            y: size.height * box.y / viewport.height,
            width: size.width * box.width / viewport.width,
            height: size.height * box.height / viewport.height
        )
    }

    private func replayClick() {
        guard state.cursorAction == .click else { return }
        ripple = false
        withAnimation(.easeOut(duration: 0.42)) {
            ripple = true
        }
    }
}

private struct ComputerUseCursor: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 4.2, y: 2.8))
            path.addLine(to: CGPoint(x: 19, y: 11.4))
            path.addLine(to: CGPoint(x: 12.6, y: 12.9))
            path.addLine(to: CGPoint(x: 16.2, y: 20.1))
            path.addLine(to: CGPoint(x: 13.8, y: 21.3))
            path.addLine(to: CGPoint(x: 10.2, y: 14))
            path.addLine(to: CGPoint(x: 6, y: 18.1))
            path.closeSubpath()
        }
        .fill(Color(red: 17 / 255, green: 24 / 255, blue: 39 / 255))
        .shadow(color: Color.white, radius: 0, y: 1)
        .shadow(color: Color.black.opacity(0.35), radius: 4, y: 3)
    }
}
