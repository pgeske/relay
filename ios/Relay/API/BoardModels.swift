import Foundation

// MARK: - Pull Request Board (`GET /api/board`)

struct Board: Decodable, Sendable {
    var lanes: [Lane]
    var updatedAt: Date?
    var error: String?
    var agentWorking: Bool
    var refreshSeconds: Int
    var tasks: TaskBoard?
}

struct Lane: Decodable, Sendable, Identifiable {
    var id: String
    var title: String
    var hint: String
    var hot: Bool
    var cards: [PRCard]

    var symbol: String {
        switch id {
        case "draft": "doc.plaintext"
        case "agent-review": "sparkles"
        case "changes-requested": "exclamationmark.bubble.fill"
        case "human-review": "person.2"
        case "approved-blocked": "exclamationmark.triangle.fill"
        case "ready": "checkmark.circle.fill"
        case "merged": "arrow.triangle.merge"
        default: "circle"
        }
    }
}

struct PRCard: Decodable, Sendable, Identifiable {
    var ref: String
    var repo: String
    var repoName: String
    var number: Int
    var url: URL
    var title: String
    var ticket: String?
    var updatedAt: Date
    var idleDays: Int
    var stale: Bool
    var mergedAt: Date?
    var age: Age
    var rows: [CardRow]
    var notices: [CardNotice]
    var session: PRSession?
    var steps: [BoardAction]
    var menu: [BoardAction]?
    var running: String?
    var close: BoardAction?
    var task: TaskChip?

    var id: String { ref }

    func takingOn(_ request: BoardAction) -> PRCard {
        var card = self
        if steps.contains(request) { card.running = request.running }
        card.steps = []
        card.rows = rows.map { row in
            guard let action = row.action else { return row }
            var plain = row
            plain.running = action == request
            plain.action = nil
            plain.hint = nil
            return plain
        }
        card.session?.busy = true
        return card
    }
}

struct TaskChip: Decodable, Sendable, Hashable {
    var id: Int
    var ref: String
    var title: String
    var hue: Int
}

struct Age: Decodable, Sendable, Hashable {
    var text: String
    var tone: Tone
    var hint: String?
}

struct CardRow: Decodable, Sendable, Hashable {
    var kind: String
    var label: String
    var value: String
    var tone: Tone
    var hint: String?
    var running: Bool
    var action: BoardAction?
    var detail: AgentDetail?
    var link: URL?
    var items: [RowItem]?
}

struct RowItem: Decodable, Sendable, Hashable {
    var text: String
    var note: String?
    var tone: Tone
    var hint: String?
    var link: URL?
    var done: Bool
}

struct CardNotice: Decodable, Sendable, Hashable {
    var tone: Tone
    var text: String
    var hint: String?
    var detail: AgentDetail?
}

enum Tone: String, Decodable, Sendable {
    case ok, bad, wait, muted, warn, link, ghost

    init(from decoder: any Decoder) throws {
        self = Tone(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .muted
    }
}

struct BoardAction: Decodable, Sendable, Hashable {
    var action: String
    var label: String
    var hint: String
    var running: String?
    var confirm: ActionConfirm?
    var stalled: Bool?

    var symbol: String {
        switch action {
        case "review": "sparkles"
        case "merge": "arrow.triangle.merge"
        case "fix-ci": "wrench.and.screwdriver"
        case "address-feedback": "bubble.left.and.text.bubble.right"
        case "ask-approval": "paperplane.fill"
        case "bump": "bell.badge"
        case "mark-bumped": "bell.slash"
        case "skip-review": "forward.end"
        case "require-review": "sparkles"
        case "refresh": "arrow.clockwise"
        case "open", "open-session": "bubble.left.and.bubble.right"
        case "start": "play.fill"
        case "approve-plan": "checkmark.seal.fill"
        case "ship": "paperplane.fill"
        case "send-back": "arrow.uturn.backward"
        case "block": "pause.circle"
        case "resume": "play.circle.fill"
        case "unblock": "play.circle"
        case "done": "checkmark.circle"
        case "reopen": "arrow.counterclockwise"
        case "delete": "trash"
        case "close", "close-session": "xmark.circle"
        case "track": "plus.circle"
        case "dismiss": "eye.slash"
        default: "chevron.right"
        }
    }
}

struct ActionConfirm: Decodable, Sendable, Hashable {
    var title: String
    var message: String
    var button: String
    var destructive: Bool
}

struct AgentDetail: Decodable, Sendable, Hashable, Identifiable {
    var title: String
    var verdict: String
    var tone: Tone
    var commit: String
    var at: Date
    var note: String?
    var summary: String?

    var id: String { "\(title)-\(commit)-\(at.timeIntervalSince1970)" }
}

struct PRSession: Decodable, Sendable, Hashable {
    enum State: String, Decodable, Sendable {
        case open, working, closed

        init(from decoder: any Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .open
        }
    }

    var title: String
    var state: State
    var paneId: String?
    var busy: Bool
    var open: BoardAction
}

// MARK: - Tasks Board (`GET /api/board` -> `tasks`)

struct TaskBoard: Decodable, Sendable {
    var columns: [TaskColumn]
    var untracked: [UntrackedSession]
    var needsYou: Int
    var overview: Overview?
}

struct Overview: Decodable, Sendable {
    var upNext: [UpNext]
    var toBump: [Int]?
    var workstreams: [Workstream]
    var counts: OverviewCounts
}

struct UpNext: Decodable, Sendable, Identifiable {
    var id: Int
    var why: String
    var workstream: String?
}

struct Workstream: Decodable, Sendable, Identifiable {
    var id: String
    var name: String
    var summary: String?
    var taskIds: [Int]
    var parts: [WorkstreamPart]
    var needsYou: Int
    var toBump: Int?
    var shipped: Int
}

struct WorkstreamPart: Decodable, Sendable, Identifiable {
    var id: String
    var name: String
    var taskIds: [Int]
}

struct OverviewCounts: Decodable, Sendable {
    var moving: Int
    var bump: Int?
    var waiting: Int
    var hold: Int?
    var parked: Int
}

struct TaskColumn: Decodable, Sendable, Identifiable {
    var id: String
    var title: String
    var hint: String
    var cards: [TaskCard]
}

struct TaskCard: Decodable, Sendable, Identifiable {
    var id: Int
    var ref: String
    var title: String
    var details: String?
    var hue: Int
    var stage: String
    var stageLabel: String
    var turn: Turn
    var status: TaskStatus?
    var plan: Plan?
    var finish: Finish?
    var prs: [TaskPR]
    var dependsOn: [RelatedTask]?
    var neededBy: [RelatedTask]?
    var session: TaskSession?
    var steps: [BoardAction]
    var running: String?
    var menu: [BoardAction]
    var history: [HistoryItem]
    var updatedAt: Date
    var brief: String?

    var unshippedWaitsOn: [RelatedTask] { (dependsOn ?? []).filter { !$0.shipped } }
    var unshippedBlocks: [RelatedTask] { (neededBy ?? []).filter { !$0.shipped } }
}

struct RelatedTask: Decodable, Sendable, Identifiable, Hashable {
    var id: Int
    var hue: Int?
    var ref: String
    var title: String
    var shipped: Bool
}

struct TaskStatus: Decodable, Sendable, Hashable {
    var text: String
    var ago: String
    var auto: Bool
}

struct Turn: Decodable, Sendable, Hashable {
    var id: String
    var label: String
    var reason: String?
    var since: String?

    var needsYou: Bool { id == "you" }
    var needsBump: Bool { id == "bump" }
    var isWorking: Bool { id == "agent" || id == "progress" }
    var isWaiting: Bool { id == "bump" || id == "others" || id == "hold" }

    var symbol: String {
        switch id {
        case "you": "exclamationmark.circle.fill"
        case "agent", "progress": "sparkles"
        case "bump": "bell.badge.fill"
        case "others": "clock.fill"
        case "hold": "hourglass"
        case "blocked": "pause.circle.fill"
        case "done": "checkmark.circle.fill"
        case "idea": "circle.dashed"
        default: "circle"
        }
    }
}

struct Plan: Decodable, Sendable, Hashable {
    var text: String
    var at: Date
    var revision: String
    var awaiting: Bool
    var approved: Bool
}

struct Finish: Decodable, Sendable, Hashable {
    var text: String?
    var at: Date
    var awaiting: Bool
}

struct TaskPR: Decodable, Sendable, Hashable, Identifiable {
    var ref: String
    var repoName: String
    var number: Int
    var title: String
    var url: URL
    var state: String
    var tone: Tone

    var id: String { ref }
}

struct TaskSession: Decodable, Sendable, Hashable {
    var title: String
    var state: PRSession.State
    var paneId: String?
    var open: BoardAction
    var others: Int
}

struct HistoryItem: Decodable, Sendable, Hashable {
    var at: Date
    var text: String
    var stage: String
    var auto: Bool
}

struct UntrackedSession: Decodable, Sendable, Identifiable {
    var sessionFile: String
    var paneId: String?
    var title: String
    var folder: String?
    var state: String
    var activeAgo: String?
    var open: BoardAction
    var track: BoardAction
    var dismiss: BoardAction
    var close: BoardAction?

    var id: String { sessionFile }
}

// MARK: - Board Actions & Creation

enum ActionTarget: Hashable, Sendable {
    case pr(String)
    case task(Int)
    case session(String)

    var key: String {
        switch self {
        case .pr(let ref): "pr \(ref)"
        case .task(let id): "task \(id)"
        case .session(let file): "session \(file)"
        }
    }
}

struct NewTaskPayload: Encodable, Sendable {
    var details: String
    var images: [InputImage]
    var approvePlan: Bool
    var start: Bool
    var model: String?
    var thinkingLevel: String?
}

struct ModelChoices: Decodable, Sendable {
    var models: [ModelOption]
    var defaults: Defaults?

    struct Defaults: Decodable, Sendable {
        var model: String?
        var thinkingLevel: String?
    }

    func option(_ selector: String?) -> ModelOption? {
        models.first { $0.selector == selector }
    }

    var providers: [String] {
        var seen: Set<String> = []
        return models.map(\.provider).filter { seen.insert($0).inserted }
    }
}

struct BoardActionResponse: Sendable {
    var ok: Bool
    var status: Int
    var message: String
    var silent: Bool
    var openedSession: Bool
    var paneId: String?
    var task: Int?
}

enum BoardDecoder {
    /// Decodes ISO 8601 dates both with and without fractional seconds (relay vs GitHub).
    static func make() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = Timestamps.parse(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO 8601 date: \(string)")
        }
        return decoder
    }
}
