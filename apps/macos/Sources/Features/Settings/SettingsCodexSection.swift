import SwiftUI

struct SettingsCodexAccountSection: View {
    let credentials: [String: String]
    var forRealtimeVoice = false
    @State private var controller = CodexAccountController.shared

    var body: some View {
        SettingsFieldRow(label: "ChatGPT account") {
            VStack(alignment: .leading, spacing: 10) {
                if let account = controller.account, account.authenticated {
                    Text(account.email ?? "Signed in with ChatGPT")
                        .font(.system(size: 13, weight: .medium))
                    Text("Authentication: ChatGPT · Plan: \(account.plan ?? "Unknown")")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    ForEach(account.limits, id: \.self) { line in
                        Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if let error = account.limitsError {
                        Text(error).font(.system(size: 11)).foregroundStyle(.orange)
                    } else if account.limits.isEmpty {
                        Text("Usage limits are currently unavailable.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Button("Sign out") { Task { await controller.signOut(credentials: credentials) } }
                } else if let login = controller.login {
                    Text("Finish signing in with ChatGPT in your browser.").font(.system(size: 12))
                    if let code = login.userCode {
                        Text("Device code: \(code)").font(.system(size: 14, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    }
                    if let raw = login.url, let url = URL(string: raw), url.scheme == "https" {
                        Link("Open sign-in page", destination: url)
                    }
                    Button("Cancel sign-in") { Task { await controller.cancelLogin() } }
                } else {
                    if let mode = controller.account?.authMode, mode != "chatgpt" {
                        Text("Current authentication: \(mode). Sign in with ChatGPT to use your subscription.").font(.system(size: 11))
                    }
                    HStack {
                        Button("Sign in with ChatGPT") { Task { await controller.signIn(credentials: credentials, deviceCode: false) } }
                            .buttonStyle(.borderedProminent)
                        Button("Use device code") { Task { await controller.signIn(credentials: credentials, deviceCode: true) } }
                    }
                }
                HStack {
                    Button("Refresh account & limits") { Task { await controller.refresh(credentials: credentials) } }
                    if controller.isBusy { ProgressView().controlSize(.small) }
                }
                if let error = controller.error { Text(error).font(.system(size: 11)).foregroundStyle(.orange).textSelection(.enabled) }
                if let notice = controller.notice { Text(notice).font(.system(size: 11)).foregroundStyle(.secondary) }
                Text(forRealtimeVoice
                     ? "Realtime voice on this Mac shares your Webuildfy Codex sign-in. Signing out here also signs out Codex."
                     : "Uses your eligible ChatGPT plan with its usage limits. Codex securely manages sign-in and token renewal on this Mac. No API key is required.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .disabled(controller.isBusy)
            .task { await controller.refresh(credentials: credentials) }
        }
    }
}
