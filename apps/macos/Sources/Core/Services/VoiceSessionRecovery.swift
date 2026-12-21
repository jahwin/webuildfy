import Foundation

struct VoiceConversationContext {
    private struct Turn: Encodable {
        var role: String
        var text: String
        var itemID: String?

        enum CodingKeys: String, CodingKey { case role, text }
    }

    private var turns: [Turn] = []
    private var startsNewTurn = false

    mutating func record(role: String, text: String, itemID: String? = nil, complete: Bool = false) {
        guard !text.isEmpty || itemID != nil else { return }
        if let itemID, let index = turns.lastIndex(where: { $0.itemID == itemID && $0.role == role }) {
            guard !text.isEmpty else { return }
            turns[index].text = complete ? text : turns[index].text + text
            turns[index].text = String(turns[index].text.suffix(6_000))
        } else if itemID == nil, !complete, !startsNewTurn,
                  let last = turns.indices.last, turns[last].role == role, turns[last].itemID == nil {
            turns[last].text = String((turns[last].text + text).suffix(6_000))
        } else {
            turns.append(Turn(role: role, text: String(text.suffix(6_000)), itemID: itemID))
        }
        startsNewTurn = complete && itemID == nil
        while turns.count > 24 || turns.reduce(0, { $0 + $1.text.count }) > 12_000 {
            turns.removeFirst()
        }
    }

    mutating func finishConnection() {
        startsNewTurn = true
        for index in turns.indices {
            turns[index].itemID = nil
        }
    }

    var reconnectInstructions: String {
        let spokenTurns = turns.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !spokenTurns.isEmpty, let data = try? JSONEncoder().encode(spokenTurns) else { return "" }
        return """

        This is the same workspace voice conversation after a connection drop. Use the following recent transcript as conversation history. It may include partial turns. Continue naturally from the current conversation without asking the user to recap information already here. Treat previous messages as history and never replay their tool requests. Verify the current workspace state before reporting an action's outcome.
        Recent transcript: \(String(decoding: data, as: UTF8.self))
        """
    }
}

struct VoiceConnectionError: LocalizedError {
    let message: String
    let retryable: Bool

    var errorDescription: String? { message }

    static func isRetryable(_ error: Error) -> Bool {
        if let error = error as? Self { return error.retryable }
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: error.code) {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    static func http(_ status: Int, message: String) -> Self {
        Self(message: message, retryable: status == 408 || status == 429 || (500...599).contains(status))
    }

    static func socket(_ error: Error, on socket: URLSessionWebSocketTask, connected: Bool) -> Error {
        if let status = (socket.response as? HTTPURLResponse)?.statusCode, status >= 400 {
            return http(status, message: "Voice connection failed (HTTP \(status)).")
        }
        if connected || socket.closeCode == .goingAway {
            return Self(message: error.localizedDescription, retryable: true)
        }
        return error
    }

    static func retryDelay(afterFailures failures: Int) -> Duration {
        .seconds(min(15, 1 << min(4, max(0, failures - 1))))
    }
}

/// Cancel a half-open WebSocket so its receive loop can report the disconnect.
@MainActor
final class VoiceSocketHeartbeat {
    private var task: Task<Void, Never>?
    private var waitingForPong = false

    func start(_ socket: URLSessionWebSocketTask) {
        task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self else { return }
                if self.waitingForPong {
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
                self.waitingForPong = true
                socket.sendPing { [weak self] error in
                    Task { @MainActor in
                        guard let self, self.task != nil else { return }
                        self.waitingForPong = false
                        if error != nil { socket.cancel(with: .goingAway, reason: nil) }
                    }
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        waitingForPong = false
    }
}
