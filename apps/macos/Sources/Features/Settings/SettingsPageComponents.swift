import SwiftUI

struct SettingsCategoriesSidebar: View {
    @Binding var activeSection: SettingsSection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                Text("Manage your app preferences.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    categoryGroup("Personal", sections: [.general])
                    categoryGroup("AI & Models", sections: [.voice, .commitMessages, .previewAutomation, .codingAgent])
                    categoryGroup("Workspace", sections: [.previewWelcome, .previewSizes, .projectsData])
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 18)
            }
        }
        .frame(width: 232)
        .background(Color(red: 9 / 255, green: 9 / 255, blue: 9 / 255).opacity(0.78))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
        }
    }

    private func categoryGroup(_ label: String, sections: [SettingsSection]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .kerning(1)
                .textCase(.uppercase)
                .foregroundStyle(Color.white.opacity(0.3))
                .padding(.horizontal, 10)

            ForEach(sections) { section in
                Button {
                    activeSection = section
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.systemImage)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 16)
                        Text(section.title)
                            .font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(activeSection == section ? Color(red: 237 / 255, green: 233 / 255, blue: 254 / 255) : Color.white.opacity(0.58))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(activeSection == section ? StarterTheme.violet.opacity(0.14) : Color.clear)
                            .overlay {
                                if activeSection == section {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.18), lineWidth: 1)
                                }
                            }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct SettingsPageHeader: View {
    let section: SettingsSection
    var isSaving: Bool
    var isSaveDisabled: Bool
    var onClose: (() -> Void)?
    let onSave: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.035))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
                    Image(systemName: section.systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(red: 216 / 255, green: 205 / 255, blue: 255 / 255).opacity(0.9))
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 3) {
                    Text(section.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.94))
                    Text(section.description)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Button(action: onSave) {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("Save changes")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color(red: 250 / 255, green: 245 / 255, blue: 255 / 255))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(StarterTheme.violet.opacity(0.88))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(red: 167 / 255, green: 139 / 255, blue: 250 / 255).opacity(0.3), lineWidth: 1)
                        }
                }
            }
            .buttonStyle(.plain)
            .disabled(isSaveDisabled || isSaving)
            .opacity(isSaveDisabled ? 0.55 : 1)

            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .frame(width: 36, height: 36)
                        .background {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(0.04))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }
}

struct SettingsAlertBanner: View {
    let message: String
    let isError: Bool

    var body: some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundStyle(isError ? Color(red: 252 / 255, green: 165 / 255, blue: 165 / 255) : Color(red: 134 / 255, green: 239 / 255, blue: 172 / 255))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isError ? Color.red.opacity(0.08) : Color.green.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isError ? Color.red.opacity(0.25) : Color.green.opacity(0.25), lineWidth: 1)
                    }
            }
    }
}

struct SettingsFieldRow<Content: View>: View {
    let label: String
    var alignTop = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: alignTop ? .top : .center, spacing: 32) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.82))
                .frame(width: 144, alignment: .leading)

            content()
                .frame(maxWidth: 480, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.075)).frame(height: 1)
        }
    }
}

struct SettingsStyledTextField: View {
    @Binding var text: String
    var placeholder: String = ""
    var isSecure = false

    var body: some View {
        Group {
            if isSecure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
        )
    }
}

struct SettingsPersonalityEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 13))
            .foregroundStyle(Color.white.opacity(0.92))
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(minHeight: 220, maxHeight: 320)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
            )
    }
}

struct SettingsSoundToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button {
                isOn.toggle()
            } label: {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Color(red: 124 / 255, green: 106 / 255, blue: 247 / 255) : Color.white.opacity(0.16))
                        .frame(width: 40, height: 23)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 18, height: 18)
                        .padding(3)
                }
            }
            .buttonStyle(.plain)

            Text(isOn ? "On" : "Muted")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.72))
        }
    }
}

struct SettingsListRow: View {
    let title: String
    let meta: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.8))
                if onRemove != nil, !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.35))
                }
            }
            Spacer()
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            } else {
                Text(meta)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.38))
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.075)).frame(height: 1)
        }
    }
}

struct SettingsSubsectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.82))
            .padding(.bottom, 4)
    }
}
