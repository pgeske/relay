import Foundation

// Your tasks as relay's server shapes them for this app, in `GET /api/board`'s `tasks`, typed in
// src/board/taskBoard.ts. As with PRs, the server decides what each card says and offers.

struct TaskBoard: Decodable, Sendable {
    /// Left to right in the order work moves, from Ideas to Shipped.
    var columns: [TaskColumn]
    /// Open sessions no task knows about.
    var untracked: [UntrackedSession]
    var needsYou: Int
    /// Absent on servers that predate the overview.
    var overview: Overview?
}

/// The board at a glance: what needs you, best first, then each workstream and its open tasks, by card id.
struct Overview: Decodable, Sendable {
    var upNext: [UpNext]
    /// Tasks waiting on people for 24h+ that you may want to bump; absent on older servers.
    var toBump: [Int]?
    var workstreams: [Workstream]
    var counts: OverviewCounts
}

struct UpNext: Decodable, Sendable, Identifiable {
    var id: Int
    /// Why it's ranked there: "Unblocks T-4 · Waiting 2h".
    var why: String
    /// The workstream it's part of: "Search › Indexing".
    var workstream: String?
}

/// A broad effort relay found among your tasks, with its parts; or (`id` "") the open tasks in none.
struct Workstream: Decodable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Where it stands, in a line relay's model wrote.
    var summary: String?
    /// Its open tasks in none of its parts, your move first.
    var taskIds: [Int]
    var parts: [WorkstreamPart]
    /// Its open tasks that need you, its parts' included.
    var needsYou: Int
    /// Its open tasks waiting on people for 24h+, its parts' included; absent on older servers.
    var toBump: Int?
    /// Shipped in the last week.
    var shipped: Int
}

/// A distinct piece of a workstream, like Indexing in Search rollout.
struct WorkstreamPart: Decodable, Sendable, Identifiable {
    var id: String
    var name: String
    var taskIds: [Int]
}

/// Open tasks not waiting on you.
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
    /// Your move on top, then the agent's, then others', then what's parked.
    var cards: [TaskCard]
}

struct TaskCard: Decodable, Sendable, Identifiable {
    var id: Int
    /// "T-12".
    var ref: String
    var title: String
    var details: String?
    /// Whether the agent pauses for plan approval before carrying out the task.
    var approvePlan: Bool?
    var reviewLink: String?
    /// Model (`provider/id`) its sessions start on; nil for omp's default.
    var model: String?
    /// Thinking level its sessions start on; nil for omp's default.
    var thinkingLevel: String?
    /// Its color, shared with its PRs' chips.
    var hue: Int
    var stage: String
    var stageLabel: String
    /// Whose move it is.
    var turn: Turn
    /// The agent's latest report.
    var status: TaskStatus?
    var plan: Plan?
    /// Why its agent says it's done, once it said so.
    var finish: Finish?
    var prs: [TaskPR]
    /// Absent on servers predating task dependencies.
    var dependsOn: [RelatedTask]?
    var neededBy: [RelatedTask]?
    var session: TaskSession?
    var steps: [BoardAction]
    /// Said in the step's place for the moment between a control the window ran (Start, Approve
    /// Plan) and the server's board catching up; the server never sends it.
    var running: String?
    var menu: [BoardAction]
    var history: [HistoryItem]
    var updatedAt: Date
    /// Where it stands in a few words, for a one-line row; absent on servers that predate the overview.
    var brief: String?
}

extension TaskCard {
    var unshippedWaitsOn: [RelatedTask] { (dependsOn ?? []).filter { !$0.shipped } }
    var unshippedBlocks: [RelatedTask] { (neededBy ?? []).filter { !$0.shipped } }
    /// Whether this task is still an unstarted idea that can be shaped like a ticket before launching.
    var isIdea: Bool { stage == "idea" }
}

struct RelatedTask: Decodable, Sendable, Identifiable {
    var id: Int
    /// Its card's color; absent on servers that predate it.
    var hue: Int?
    var ref: String
    var title: String
    var shipped: Bool
}

struct TaskStatus: Decodable, Sendable, Hashable {
    var text: String
    var ago: String
    /// Relay's watcher reported it because the agent forgot.
    var auto: Bool
}

struct Turn: Decodable, Sendable, Hashable {
    /// "you", "agent", "progress", "bump", "others", "hold", "blocked", "idle", "idea", or "done".
    var id: String
    /// "Needs you", "Agent working", "Time to bump", "Waiting on others", "On hold".
    var label: String
    /// What exactly it waits on, when the label doesn't say it all.
    var reason: String?
    /// How long it's been so, like "12m".
    var since: String?

    var needsYou: Bool { id == "you" }
    var needsBump: Bool { id == "bump" }
    var isWaiting: Bool { id == "bump" || id == "others" || id == "hold" }
}

struct Plan: Decodable, Sendable, Hashable {
    var text: String
    var at: Date
    /// Which plan this is; approving names it, so a plan revised since you read it isn't approved.
    var revision: String
    /// It waits for your approval.
    var awaiting: Bool
    var approved: Bool
}

struct Finish: Decodable, Sendable, Hashable {
    /// What the agent did and how it checked.
    var text: String?
    var at: Date
    /// It waits for you to approve it or send it back.
    var awaiting: Bool
}

struct TaskPR: Decodable, Sendable, Hashable, Identifiable {
    var ref: String
    var repoName: String
    var number: Int
    var title: String
    var url: URL
    /// Its PR board lane, in words.
    var state: String
    var tone: Tone

    var id: String { ref }
}

struct TaskSession: Decodable, Sendable, Hashable {
    var title: String
    var onTask: Bool?
    var model: String?
    var state: Session.State
    var open: BoardAction
    /// The task's other sessions.
    var others: Int
}

struct HistoryItem: Decodable, Sendable, Hashable {
    var at: Date
    var text: String
    var stage: String
    /// Relay's watcher reported it, not the agent.
    var auto: Bool
}

struct UntrackedSession: Decodable, Sendable, Identifiable {
    var sessionFile: String
    var title: String
    var folder: String?
    var state: String
    var activeAgo: String?
    var open: BoardAction
    var track: BoardAction
    var dismiss: BoardAction
    /// Nil from a relay too old to close sessions.
    var close: BoardAction?

    var id: String { sessionFile }
}

/// What a control acts on: a PR card, a task card, or an open session no task knows about.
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

/// A task as the New Task sheet sends it. It has no title: relay names it from its details.
struct NewTask: Encodable, Sendable {
    var details: String
    var reviewLink: String?
    /// Screenshots pasted into its details; the server saves them and lists their paths in its details.
    var images: [Image]
    var approvePlan: Bool
    /// Start a session on it now, rather than keeping it as an idea.
    var start: Bool
    /// The model its sessions start on, as `provider/id`; nil for omp's default.
    var model: String?
    /// Their thinking level; nil for omp's default.
    var thinkingLevel: String?

    struct Image: Encodable, Sendable {
        var base64: String
        var mimeType: String
    }
}

/// Distinguishes "leave this field alone" from "explicitly set or clear (null) this field".
enum PatchField<T: Encodable & Sendable>: Sendable {
    case unchanged
    case set(T)
}

/// Partial update for an existing task (`POST /api/board/tasks/actions/edit`).
struct TaskEdit: Encodable, Sendable {
    var task: Int
    var title: String?
    var details: PatchField<String?> = .unchanged
    var images: [NewTask.Image] = []
    var approvePlan: Bool?
    var model: PatchField<String?> = .unchanged
    var thinkingLevel: PatchField<String?> = .unchanged
    var start = false

    private enum CodingKeys: String, CodingKey {
        case task, title, details, images, approvePlan, model, thinkingLevel, start
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(task, forKey: .task)
        if let title { try container.encode(title, forKey: .title) }
        if case .set(let value) = details { try container.encode(value, forKey: .details) }
        if !images.isEmpty { try container.encode(images, forKey: .images) }
        if let approvePlan { try container.encode(approvePlan, forKey: .approvePlan) }
        if case .set(let value) = model { try container.encode(value, forKey: .model) }
        if case .set(let value) = thinkingLevel { try container.encode(value, forKey: .thinkingLevel) }
        if start { try container.encode(true, forKey: .start) }
    }
}

/// The models omp can start a session on, from `GET /api/models`, and the one it starts on by default.
struct ModelChoices: Decodable, Sendable {
    var models: [ModelOption]
    var defaults: Defaults

    struct Defaults: Decodable, Sendable {
        var model: String?
        var thinkingLevel: String?
    }

    func option(_ selector: String?) -> ModelOption? {
        models.first { $0.selector == selector }
    }

    /// "Opus 5.5 · Medium": what a session will run on, with omp's configured defaults filled in.
    func summary(model: String?, level: String?) -> String {
        let selector = model ?? defaults.model
        let option = option(selector)
        let name = option?.shortName ?? selector?.split(separator: "/").last.map(String.init) ?? "Default model"
        guard let resolvedLevel = level ?? defaults.thinkingLevel, option?.thinkingLevels.isEmpty == false else { return name }
        return "\(name) · \(ModelOption.levelLabel(resolvedLevel))"
    }

    /// Fallback label when `/api/models` hasn't loaded yet, shown only if the task names a model.
    static func fallbackSummary(model: String?, level: String?) -> String? {
        guard let model else { return nil }
        let name = model.split(separator: "/").last.map(String.init) ?? model
        guard let level else { return name }
        return "\(name) · \(ModelOption.levelLabel(level))"
    }

    /// Providers in the order omp lists them, without repeats.
    var providers: [String] {
        var seen: Set<String> = []
        return models.map(\.provider).filter { seen.insert($0).inserted }
    }
}

struct ModelOption: Decodable, Sendable, Identifiable {
    /// `provider/id`, what `omp --model` takes.
    var selector: String
    var name: String
    var provider: String
    /// The levels `omp --thinking` takes for it; empty when it can't think.
    var thinkingLevels: [String]

    var id: String { selector }

    /// "Claude Opus 5.5" reads as "Opus 5.5" on a chip that's already about models.
    var shortName: String { name.hasPrefix("Claude ") ? String(name.dropFirst("Claude ".count)) : name }

    static func levelLabel(_ level: String) -> String {
        level == "xhigh" ? "Extra High" : level.prefix(1).uppercased() + level.dropFirst()
    }
}
