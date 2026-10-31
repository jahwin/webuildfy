import AppKit
import Foundation
import Observation

struct CodexLogin: Sendable, Equatable {
    let id: String
    let url: String?
    let userCode: String?

    init?(_ data: [String: Any]) {
        guard let id = data["loginId"] as? String else { return nil }
        self.id = id
        url = data["authUrl"] as? String ?? data["verificationUrl"] as? String
        userCode = data["userCode"] as? String
    }
}

struct CodexAccountSnapshot: Sendable, Equatable {
    let authenticated: Bool
    let authMode: String?
    let email: String?
    let plan: String?
    let limits: [String]
    let limitsError: String?
    let version: String?

    init?(_ data: [String: Any]) {
        guard let account = data["account"] as? [String: Any], account["authenticated"] != nil else { return nil }
        authenticated = account["authenticated"] as? Bool ?? false
        authMode = account["authMode"] as? String
        email = account["email"] as? String
        plan = account["planType"] as? String
        version = data["version"] as? String
        limitsError = data["rateLimitsError"] as? String
        let rates = data["rateLimits"] as? [String: Any] ?? [:]
        let byId = rates["rateLimitsByLimitId"] as? [String: [String: Any]]
        var snapshots: [(String, [String: Any])] = []
        if let byId, !byId.isEmpty {
            snapshots = byId.keys.sorted().map { ($0, byId[$0]!) }
        } else if let legacy = rates["rateLimits"] as? [String: Any] { snapshots = [("Codex", legacy)] }
        limits = snapshots.flatMap { name, snapshot in
            ["primary", "secondary"].compactMap { key -> String? in
                guard let window = snapshot[key] as? [String: Any], let used = window["usedPercent"] as? NSNumber else { return nil }
                var label = "\(name) · \(key == "primary" ? "Primary" : "Secondary"): \(Int(max(0, min(100, 100 - used.doubleValue))))% remaining"
                if let reset = window["resetsAt"] as? NSNumber {
                    label += " · Resets \(Date(timeIntervalSince1970: reset.doubleValue).formatted(date: .abbreviated, time: .shortened))"
                }
                return label
            }
        }
    }
}

@MainActor
@Observable
final class CodexAccountController {
    static let shared = CodexAccountController()
    var account: CodexAccountSnapshot?
    var login: CodexLogin?
    var error: String?
    var notice: String?
    var isBusy = false
    private var credentials: [String: String] = [:]
    private var completedLogins: [String: Bool] = [:]

    private init() {
        CodingAgentClient.shared.onCodexAccountEvent = { [weak self] event in self?.handle(event) }
    }

    func refresh(credentials: [String: String]) async {
        guard !isBusy else { return }
        self.credentials = credentials
        isBusy = true
        defer { isBusy = false }
        let result = await CodingAgentClient.shared.codexAccountCommand("codexAccount", credentials: credentials)
        if result.ok { account = result.codexAccount; error = nil }
        else { account = nil; error = result.error ?? "Could not read the Codex account." }
    }

    func signIn(credentials: [String: String], deviceCode: Bool) async {
        guard !isBusy else { return }
        self.credentials = credentials
        isBusy = true
        error = nil; notice = nil
        let result = await CodingAgentClient.shared.codexAccountCommand("codexLogin", credentials: credentials, deviceCode: deviceCode)
        isBusy = false
        guard result.ok, let login = result.codexLogin else { error = result.error ?? "Codex sign-in could not start."; return }
        if completedLogins[login.id] == true { await refresh(credentials: credentials) }
        else if completedLogins[login.id] == nil { self.login = login; openLogin() }
    }

    func openLogin() {
        guard let raw = login?.url, let url = URL(string: raw), url.scheme == "https" else { return }
        if !NSWorkspace.shared.open(url) { error = "Open the sign-in link to continue in your browser." }
    }

    func cancelLogin() async {
        guard let login, !isBusy else { return }
        isBusy = true
        let result = await CodingAgentClient.shared.codexAccountCommand("codexCancelLogin", credentials: credentials, loginId: login.id)
        isBusy = false
        if result.ok { self.login = nil; error = nil; notice = "Sign-in cancelled." }
        else { error = result.error ?? "Could not cancel sign-in." }
    }

    func signOut(credentials: [String: String]) async {
        guard !isBusy else { return }
        isBusy = true
        let result = await CodingAgentClient.shared.codexAccountCommand("codexLogout", credentials: credentials)
        isBusy = false
        if result.ok { account = nil; login = nil; error = nil; notice = "Signed out of Codex for Webuildfy." }
        else { error = result.error ?? "Could not sign out of Codex." }
    }

    private func handle(_ event: [String: Any]) {
        switch event["method"] as? String {
        case "account/login/completed":
            let params = event["params"] as? [String: Any] ?? [:]
            guard let id = params["loginId"] as? String else { return }
            completedLogins[id] = params["success"] as? Bool == true
            if let login, login.id != id { return }
            login = nil
            if params["success"] as? Bool == true {
                notice = "Signed in with ChatGPT."
                error = nil
                Task { await refresh(credentials: credentials) }
            } else { error = params["error"] as? String ?? "Codex sign-in failed or was cancelled." }
        case "account/updated", "account/rateLimits/updated":
            Task { await refresh(credentials: credentials) }
        case "transport/disconnected":
            account = nil; login = nil
            error = "Codex disconnected. Refresh the account to reconnect."
        default: break
        }
    }
}
