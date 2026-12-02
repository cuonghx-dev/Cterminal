import Foundation
import SwiftUI

/// What a coding agent in a terminal is doing, as reported by its hooks.
enum AgentActivity: String {
    /// Session open, no turn finished yet.
    case idle
    /// Working on a turn.
    case running
    /// Blocked on the user: a permission prompt, a question or a plan to review.
    case needsInput
    /// Finished its last turn and waits for the next prompt.
    case done

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .running: return "Running"
        case .needsInput: return "Needs input"
        case .done: return "Done"
        }
    }

    var symbolName: String {
        switch self {
        case .idle: return "pause.circle.fill"
        case .running: return "bolt.circle.fill"
        case .needsInput: return "exclamationmark.circle.fill"
        case .done: return "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .idle: return Color(nsColor: .systemGray)
        case .running: return Color(nsColor: .systemBlue)
        case .needsInput: return Color(nsColor: .systemOrange)
        case .done: return Color(nsColor: .systemGreen)
        }
    }

    /// Sort key: what needs the user first.
    var urgency: Int {
        switch self {
        case .needsInput: return 0
        case .running: return 1
        case .done: return 2
        case .idle: return 3
        }
    }
}

struct AgentStatus: Equatable {
    let agentName: String
    var activity: AgentActivity
    /// Short reason shown next to the state, e.g. the permission Claude asked for.
    var detail: String?
    var sessionId: String?
    var updatedAt: Date
}

/// Per-terminal agent state. Keyed by surface id so the state follows a terminal that is
/// dragged to another pane or tab.
final class AgentStatusStore: ObservableObject {
    static let shared = AgentStatusStore()

    @Published private(set) var statuses: [UUID: AgentStatus] = [:]

    private init() {}

    func status(forSurface surfaceId: UUID) -> AgentStatus? {
        statuses[surfaceId]
    }

    /// Agent terminals of a tab, most urgent first, keeping split order within a state.
    func statuses(for surfaces: [TerminalSurface]) -> [(surfaceId: UUID, status: AgentStatus)] {
        surfaces.enumerated()
            .compactMap { index, surface in
                statuses[surface.id].map { (index: index, surfaceId: surface.id, status: $0) }
            }
            .sorted { lhs, rhs in
                if lhs.status.activity.urgency != rhs.status.activity.urgency {
                    return lhs.status.activity.urgency < rhs.status.activity.urgency
                }
                return lhs.index < rhs.index
            }
            .map { (surfaceId: $0.surfaceId, status: $0.status) }
    }

    func set(
        surfaceId: UUID,
        agentName: String,
        activity: AgentActivity,
        detail: String? = nil,
        sessionId: String? = nil
    ) {
        let previous = statuses[surfaceId]
        let status = AgentStatus(
            agentName: agentName,
            activity: activity,
            detail: detail,
            sessionId: sessionId ?? previous?.sessionId,
            updatedAt: Date()
        )
        if previous?.agentName == status.agentName,
           previous?.activity == status.activity,
           previous?.detail == status.detail,
           previous?.sessionId == status.sessionId {
            return
        }
        statuses[surfaceId] = status
    }

    func clear(surfaceId: UUID) {
        guard statuses[surfaceId] != nil else { return }
        statuses.removeValue(forKey: surfaceId)
    }
}

// MARK: - Claude Code hooks

/// Turns Claude Code hook events into agent state and notifications.
///
/// The `claude` shell function passes hooks to Claude via `--settings`; each one runs
/// `cter-claude-hook.sh <event>`, which forwards the hook payload to the `claude_hook`
/// socket command. Events:
/// - `session-start`: agent present, idle.
/// - `prompt-submit`: running; earlier alerts from this terminal are marked read.
/// - `pre-tool-use` (AskUserQuestion, ExitPlanMode): needs input, with the question.
/// - `post-tool-use`: a tool finished, so any permission prompt or question was answered.
/// - `push-notification`: Claude's PushNotification tool ran; shown as a notification.
/// - `notification`: permission or input prompts from Claude.
/// - `stop`: turn finished, with Claude's last message.
/// - `session-end`: agent gone.
enum ClaudeHookHandler {
    static let agentName = "Claude Code"
    private static let notificationTitle = "Claude Code"

    static func handle(event: String, surfaceId: UUID, tabId: UUID, payload: [String: Any]) {
        let store = AgentStatusStore.shared
        let notifications = TerminalNotificationStore.shared
        let sessionId = payload["session_id"] as? String

        switch event {
        case "session-start":
            store.set(surfaceId: surfaceId, agentName: agentName, activity: .idle, sessionId: sessionId)

        case "prompt-submit":
            store.set(surfaceId: surfaceId, agentName: agentName, activity: .running, sessionId: sessionId)
            notifications.markRead(forTabId: tabId, surfaceId: surfaceId)

        case "pre-tool-use":
            guard let question = inputRequest(fromToolPayload: payload) else { return }
            store.set(
                surfaceId: surfaceId,
                agentName: agentName,
                activity: .needsInput,
                detail: question.subtitle,
                sessionId: sessionId
            )
            notifications.addNotification(
                tabId: tabId,
                surfaceId: surfaceId,
                title: notificationTitle,
                subtitle: question.subtitle,
                body: question.body
            )

        case "post-tool-use":
            guard store.status(forSurface: surfaceId)?.activity == .needsInput else { return }
            store.set(surfaceId: surfaceId, agentName: agentName, activity: .running, sessionId: sessionId)
            notifications.markRead(forTabId: tabId, surfaceId: surfaceId)

        case "push-notification":
            let input = payload["tool_input"] as? [String: Any]
            guard let message = (input?["message"] as? String).map(singleLine), !message.isEmpty else { return }
            notifications.addNotification(
                tabId: tabId,
                surfaceId: surfaceId,
                title: notificationTitle,
                subtitle: "Message",
                body: truncate(message, maxLength: 300)
            )

        case "notification":
            handleNotification(payload: payload, surfaceId: surfaceId, tabId: tabId, sessionId: sessionId)

        case "stop":
            store.set(surfaceId: surfaceId, agentName: agentName, activity: .done, sessionId: sessionId)
            let body = lastAssistantMessage(payload).map { truncate($0, maxLength: 300) } ?? "Turn finished"
            notifications.addNotification(
                tabId: tabId,
                surfaceId: surfaceId,
                title: notificationTitle,
                subtitle: completedSubtitle(cwd: payload["cwd"] as? String),
                body: body
            )

        case "session-end":
            store.clear(surfaceId: surfaceId)

        default:
            break
        }
    }

    private static func handleNotification(payload: [String: Any], surfaceId: UUID, tabId: UUID, sessionId: String?) {
        let store = AgentStatusStore.shared
        let message = (payload["message"] as? String).map(singleLine) ?? ""
        let type = (payload["notification_type"] as? String)?.lowercased() ?? ""
        let lower = message.lowercased()

        let subtitle: String
        if type == "permission_prompt" || (type.isEmpty && lower.contains("permission")) {
            subtitle = "Needs permission"
        } else if type == "elicitation_dialog" {
            subtitle = "Needs input"
        } else if type == "idle_prompt" || (type.isEmpty && lower.contains("waiting for your input")) {
            // Claude's reminder after sitting idle. The stop alert already said the turn
            // finished, so only surface it when no turn has finished yet.
            guard let current = store.status(forSurface: surfaceId)?.activity,
                  current == .running || current == .needsInput else { return }
            subtitle = "Waiting for input"
        } else if type == "auth_success" {
            return
        } else {
            guard !message.isEmpty else { return }
            notifications(tabId: tabId, surfaceId: surfaceId, subtitle: "Attention", body: message)
            return
        }

        store.set(
            surfaceId: surfaceId,
            agentName: agentName,
            activity: .needsInput,
            detail: subtitle,
            sessionId: sessionId
        )
        notifications(
            tabId: tabId,
            surfaceId: surfaceId,
            subtitle: subtitle,
            body: message.isEmpty ? subtitle : truncate(message, maxLength: 300)
        )
    }

    private static func notifications(tabId: UUID, surfaceId: UUID, subtitle: String, body: String) {
        TerminalNotificationStore.shared.addNotification(
            tabId: tabId,
            surfaceId: surfaceId,
            title: notificationTitle,
            subtitle: subtitle,
            body: body
        )
    }

    /// AskUserQuestion and ExitPlanMode stop Claude until the user answers.
    private static func inputRequest(fromToolPayload payload: [String: Any]) -> (subtitle: String, body: String)? {
        let input = payload["tool_input"] as? [String: Any]
        switch payload["tool_name"] as? String {
        case "AskUserQuestion":
            let questions = (input?["questions"] as? [[String: Any]]) ?? []
            let texts = questions.compactMap { ($0["question"] as? String).map(singleLine) }.filter { !$0.isEmpty }
            let body = texts.isEmpty ? "Claude has a question" : texts.joined(separator: " · ")
            return ("Question", truncate(body, maxLength: 300))
        case "ExitPlanMode":
            return ("Plan ready for review", "Claude wants to start on its plan")
        default:
            return nil
        }
    }

    private static func completedSubtitle(cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "Completed" }
        let name = URL(fileURLWithPath: NSString(string: cwd).expandingTildeInPath).lastPathComponent
        return name.isEmpty ? "Completed" : "Completed in \(name)"
    }

    /// Newer Claude versions put the final reply in the Stop payload; older ones only
    /// have it in the transcript.
    private static func lastAssistantMessage(_ payload: [String: Any]) -> String? {
        if let message = (payload["last_assistant_message"] as? String).map(singleLine), !message.isEmpty {
            return message
        }
        guard let path = payload["transcript_path"] as? String else { return nil }
        return lastAssistantText(transcriptPath: path)
    }

    /// Reads the tail of a Claude transcript (JSONL) and returns the last assistant text.
    private static func lastAssistantText(transcriptPath: String) -> String? {
        let url = URL(fileURLWithPath: NSString(string: transcriptPath).expandingTildeInPath)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let tailSize: UInt64 = 512 * 1024
        guard let size = try? handle.seekToEnd() else { return nil }
        let offset = size > tailSize ? size - tailSize : 0
        do { try handle.seek(toOffset: offset) } catch { return nil }
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }

        for line in text.split(separator: "\n").reversed() {
            guard line.contains("\"assistant\""),
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            let parts = content.compactMap { block -> String? in
                guard block["type"] as? String == "text" else { return nil }
                return block["text"] as? String
            }
            let joined = singleLine(parts.joined(separator: " "))
            if !joined.isEmpty { return joined }
        }
        return nil
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
    }
}
