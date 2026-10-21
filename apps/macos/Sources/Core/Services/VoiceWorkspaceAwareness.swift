import Foundation

enum CodingVoiceCue: Equatable {
    case thinking(String)
    case finished(String)
}

struct CodingProgressSnapshot: Equatable {
    var runId: String
    var status: String
    var lastCommand: String?
    var runningTitle: String?
    var summary: String?
    var summaryStatus: String?

    var summaryIsReady: Bool {
        summaryStatus == "done" || summaryStatus == "error" || summaryStatus == "stopped"
    }

    init(event: [String: Any]) {
        let run = (event["runId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        runId = run.isEmpty ? "legacy" : run
        status = event["status"] as? String ?? "idle"
        lastCommand = event["lastCommand"] as? String
        summary = event["lastCommandSummary"] as? String
        summaryStatus = event["lastCommandSummaryStatus"] as? String
        runningTitle = Self.runningTitle(in: event)
    }

    init(
        runId: String,
        status: String,
        lastCommand: String? = nil,
        runningTitle: String? = nil,
        summary: String? = nil,
        summaryStatus: String? = nil
    ) {
        self.runId = runId.isEmpty ? "legacy" : runId
        self.status = status
        self.lastCommand = lastCommand
        self.runningTitle = runningTitle
        self.summary = summary
        self.summaryStatus = summaryStatus
    }

    private static func runningTitle(in event: [String: Any]) -> String? {
        if let activities = event["activities"] as? [[String: Any]] {
            let title = activities.last(where: { ($0["status"] as? String) == "running" })?["title"] as? String
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        if let items = event["items"] as? [[String: Any]] {
            let label = items.last(where: { ($0["status"] as? String) == "in_progress" })?["label"] as? String
            let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}

/// Same timing as Electron's coding narration: a quiet progress note every few
/// seconds, then a spoken wrap-up once the real summary is ready.
struct CodingVoiceNarration {
    static let thinkingGap: TimeInterval = 8
    static let summaryWait: TimeInterval = 20

    private var working: Set<String> = []
    private var pending: Set<String> = []
    private var fallbackAt: [String: TimeInterval] = [:]
    private var fallbackCommand: [String: String] = [:]
    private var lastThinkingAt: TimeInterval = 0
    private var lastThinkingText = ""

    mutating func reset() {
        self = CodingVoiceNarration()
    }

    mutating func ingest(_ event: CodingProgressSnapshot, now: TimeInterval) -> [CodingVoiceCue] {
        let runKey = event.runId
        if event.status == "working" {
            working.insert(runKey)
            pending.remove(runKey)
            fallbackAt[runKey] = nil
            fallbackCommand[runKey] = nil
            return thinkingCue(for: event, now: now)
        }
        guard event.status == "idle" else { return [] }
        guard working.contains(runKey) || pending.contains(runKey) else { return [] }
        if !event.summaryIsReady {
            working.remove(runKey)
            pending.insert(runKey)
            if fallbackAt[runKey] == nil {
                fallbackAt[runKey] = now + Self.summaryWait
                fallbackCommand[runKey] = event.lastCommand
            }
            return []
        }
        let remaining = working.count - (working.contains(runKey) ? 1 : 0)
        let spoken = Self.finishedUpdate(
            summary: event.summary ?? "",
            remaining: remaining,
            failed: event.summaryStatus == "error"
        )
        return [finish(runKey: runKey, spoken: spoken)]
    }

    mutating func collectDue(now: TimeInterval) -> [CodingVoiceCue] {
        let keys = fallbackAt.compactMap { key, due in
            pending.contains(key) && due <= now ? key : nil
        }.sorted()
        var cues: [CodingVoiceCue] = []
        for key in keys {
            let task = Self.firstLine(fallbackCommand[key])
            let summary = task.isEmpty ? "" : "Okay, I just finished \(Self.uncapitalize(task))."
            let spoken = Self.finishedUpdate(summary: summary, remaining: working.count, failed: false)
            cues.append(finish(runKey: key, spoken: spoken))
        }
        return cues
    }

    static func workingUpdate(activity: String?, task: String?) -> String {
        let activityTitle = activity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let taskLabel = firstLine(task)
        if !activityTitle.isEmpty, !taskLabel.isEmpty {
            return "Still on it — \(uncapitalize(activityTitle)). That's for \(uncapitalize(taskLabel))."
        }
        if !activityTitle.isEmpty {
            return "Still in the project — \(uncapitalize(activityTitle))."
        }
        if !taskLabel.isEmpty {
            return "Still working through \(uncapitalize(taskLabel))."
        }
        return "Still working through that in the project."
    }

    static func finishedUpdate(summary: String, remaining: Int, failed: Bool) -> String {
        let leftover = remaining > 0
            ? " I've still got \(remaining) other \(remaining == 1 ? "thing" : "things") going."
            : ""
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "\(trimmed)\(leftover)"
        }
        if failed {
            return "That last bit didn't finish cleanly.\(leftover)"
        }
        return "Okay, that part's done.\(leftover)"
    }

    static func firstLine(_ text: String?, max: Int = 80) -> String {
        let line = text?.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(max))
    }

    static func uncapitalize(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    private mutating func thinkingCue(for event: CodingProgressSnapshot, now: TimeInterval) -> [CodingVoiceCue] {
        let text = Self.workingUpdate(activity: event.runningTitle, task: event.lastCommand)
        guard text != lastThinkingText, now - lastThinkingAt > Self.thinkingGap else { return [] }
        lastThinkingAt = now
        lastThinkingText = text
        return [.thinking(text)]
    }

    private mutating func finish(runKey: String, spoken: String) -> CodingVoiceCue {
        fallbackAt[runKey] = nil
        fallbackCommand[runKey] = nil
        working.remove(runKey)
        pending.remove(runKey)
        lastThinkingText = ""
        return .finished(spoken)
    }
}

/// Recognises "stop the coding agent" style requests in a spoken turn, so
/// stopping does not depend on the backend model picking the right tool.
enum VoiceStopIntent {
    static func asksToStopCoding(_ utterance: String, previewIsRunning: Bool) -> Bool {
        let text = " \(utterance.lowercased()) "
        guard matches(text, #"\b(stop|cancel|kill|abort|halt|terminate)\b"#) else { return false }
        if matches(text, #"\b(don'?t|do not|never|shouldn'?t|not)\s+(stop|cancel|kill|abort|halt)\b"#) { return false }
        if matches(text, #"\b(stop|quit)\s+(talking|speaking|roasting|listening|interrupting|that voice)\b"#) { return false }
        if matches(text, #"\b(cod(e|ing)|coder|agent|cursor|task|tasks|build|building|work|working|everything|all)\b"#) {
            return true
        }
        if matches(text, #"\b(preview|click|clicking|typing|computer use|browser|test|testing)\b"#) { return false }
        return !previewIsRunning
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

enum VoiceFileSummary {
    static func load(path: String, name: String, currentTask: String?) -> String {
        let url = URL(fileURLWithPath: path)
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: 12_000) ?? Data()
        } catch {
            return text(name: name, content: nil, unreadable: true, currentTask: currentTask)
        }
        if data.contains(0) {
            return text(name: name, content: nil, unreadable: false, currentTask: currentTask)
        }
        let content = String(data: data, encoding: .utf8)
        return text(name: name, content: content, unreadable: content == nil, currentTask: currentTask)
    }

    static func text(name: String, content: String?, unreadable: Bool, currentTask: String?) -> String {
        let task = currentTask?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let taskBit = task.isEmpty ? "" : " The current coding task is: \(String(task.prefix(180)))."
        if unreadable {
            return clip("The user opened \(name). The file could not be read.\(taskBit) Ask what they want to do with it.")
        }
        let body = content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if body.isEmpty {
            return clip("The user opened \(name).\(taskBit) Ask what they want to do with it, or roast the work it belongs to.")
        }
        let preview = body
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                !line.isEmpty && !line.hasPrefix("//") && !line.hasPrefix("#") && !line.hasPrefix("/*") && !line.hasPrefix("*")
            }
            .prefix(2)
            .joined(separator: " ")
        let hint = preview.isEmpty
            ? "It looks like source for the project."
            : "It starts with \(String(preview.prefix(160)))."
        return clip("The user opened \(name). \(hint)\(taskBit) Ask what they want to do with it, or roast the work it belongs to.")
    }

    private static func clip(_ text: String) -> String {
        String(text.prefix(500))
    }
}
