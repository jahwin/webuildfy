import SwiftUI

struct WorkspaceDeviceSizeDropdown: View {
    @Bindable var viewModel: ProjectWorkspaceViewModel
    @Binding var isOpen: Bool

    @State private var isAdding = false
    @State private var newLabel = ""
    @State private var newWidth = "1024"
    @State private var formError: String?
    @State private var isSaving = false

    private var options: [WorkspacePreviewDeviceOption] {
        WorkspacePreviewDeviceCatalog.options(customDevices: viewModel.customPreviewDevices)
    }

    var body: some View {
        WorkspaceFooterToolButton(
            title: viewModel.activePreviewDeviceLabel,
            systemImage: WorkspacePreviewDeviceCatalog.systemImage(
                for: viewModel.activePreviewDevice,
                customDevices: viewModel.customPreviewDevices
            ),
            tone: .device,
            isActive: isOpen,
            showsChevron: true,
            chevronOpen: isOpen
        ) {
            viewModel.reloadCustomPreviewDevices()
            isOpen.toggle()
        }
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            panel
                .padding(6)
                .onAppear { viewModel.reloadCustomPreviewDevices() }
                .onDisappear {
                    isAdding = false
                    formError = nil
                }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 4) {
                ForEach(options) { option in
                    deviceRow(option)
                }
            }

            if isAdding {
                addForm
            } else {
                Button {
                    isAdding = true
                    formError = nil
                } label: {
                    HStack(spacing: 6) {
                        WorkspaceChromeSymbol(systemImage: "plus", size: 12, weight: .semibold)
                        Text("Add responsive size")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.86))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(WorkspaceButtonStyle())
            }
        }
        .padding(12)
        .frame(width: 232)
        .background(Color(red: 18 / 255, green: 18 / 255, blue: 20 / 255).opacity(0.98))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        }
    }

    private func deviceRow(_ option: WorkspacePreviewDeviceOption) -> some View {
        let selected = option.id == viewModel.activePreviewDevice
        return Button {
            viewModel.setPreviewDevice(option.id)
            isOpen = false
            resetAddForm()
        } label: {
            HStack(spacing: 8) {
                WorkspaceChromeSymbol(systemImage: option.systemImage, size: 13, weight: .medium)
                Text(option.label)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
                if let width = option.width {
                    Text("\(width)px")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.white.opacity(selected ? 0.72 : 0.45))
                }
            }
            .foregroundStyle(selected ? Color(red: 221 / 255, green: 214 / 255, blue: 254 / 255) : Color.white.opacity(0.86))
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        selected
                            ? Color(red: 124 / 255, green: 58 / 255, blue: 237 / 255).opacity(0.18)
                            : Color.clear
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(WorkspaceButtonStyle())
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("Name")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                TextField("Large tablet", text: $newLabel)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Width (px)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                TextField("1024", text: $newWidth)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let formError {
                Text(formError)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(StarterTheme.errorText)
            }

            HStack {
                Button("Cancel") {
                    resetAddForm()
                }
                .buttonStyle(WorkspaceButtonStyle())
                .foregroundStyle(Color.white.opacity(0.72))
                .disabled(isSaving)

                Spacer()

                Button(isSaving ? "Saving…" : "Save") {
                    Task { await saveDevice() }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StarterTheme.purpleSoft)
                .disabled(isSaving)
            }
        }
        .padding(.top, 4)
    }

    private func resetAddForm() {
        isAdding = false
        newLabel = ""
        newWidth = "1024"
        formError = nil
    }

    private func saveDevice() async {
        let label = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else {
            formError = "Enter a device name."
            return
        }
        guard let width = Int(newWidth.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            formError = "Enter a valid width in pixels."
            return
        }
        if width < PreviewDeviceLimits.minWidth || width > PreviewDeviceLimits.maxWidth {
            formError = "Width must be between \(PreviewDeviceLimits.minWidth)px and \(PreviewDeviceLimits.maxWidth)px."
            return
        }

        isSaving = true
        formError = nil
        if let deviceId = await viewModel.addCustomPreviewDevice(label: label, width: width) {
            viewModel.setPreviewDevice(deviceId)
            resetAddForm()
            isOpen = false
        } else {
            formError = "Could not save preview device."
        }
        isSaving = false
    }
}
