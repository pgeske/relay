import AppKit
import SwiftUI

extension Color {
    @MainActor static var boardGreen: Color { ThemeStore.shared.current.green }
    @MainActor static var boardRed: Color { ThemeStore.shared.current.red }
    @MainActor static var boardAmber: Color { ThemeStore.shared.current.amber }
    @MainActor static var boardOrange: Color { ThemeStore.shared.current.orange }
    @MainActor static var boardBlue: Color { ThemeStore.shared.current.blue }
    @MainActor static var boardPurple: Color { ThemeStore.shared.current.purple }
    @MainActor static var boardIndigo: Color { ThemeStore.shared.current.indigo }
}

extension Tone {
    @MainActor var color: Color {
        switch self {
        case .ok: .boardGreen
        case .bad: .boardRed
        case .wait: .boardAmber
        case .warn: .boardOrange
        case .link: .boardBlue
        case .muted, .ghost: .secondary
        }
    }
}

extension Lane {
    var symbol: String {
        switch id {
        case "draft": "pencil.line"
        case "agent-review": "sparkle.magnifyingglass"
        case "changes-requested": "text.bubble.fill"
        case "human-review": "person.2.fill"
        case "approved-blocked": "hand.raised.fill"
        case "ready": "checkmark.seal.fill"
        case "merged": "arrow.triangle.merge"
        default: "circle.fill"
        }
    }

    @MainActor var tint: Color {
        switch id {
        case "draft": .gray
        case "agent-review": .boardPurple
        case "changes-requested": .boardRed
        case "human-review": .boardBlue
        case "approved-blocked": .boardOrange
        case "ready": .boardGreen
        case "merged": .boardIndigo
        default: .secondary
        }
    }
}

extension Tone {
    /// A value's text in its tone; neutral tones read as secondary text.
    @MainActor var textStyle: AnyShapeStyle {
        self == .muted || self == .ghost ? AnyShapeStyle(.secondary) : AnyShapeStyle(color)
    }
}

extension Row {
    /// The symbol beside the row's label.
    var symbol: String {
        switch kind {
        case "ci": "checklist"
        case "feedback": "text.bubble"
        case "agent": "sparkles"
        case "approvals": "person.2"
        case "slack": "bubble.left"
        default: "circle"
        }
    }
}

extension BoardAction {
    /// The symbol on a step's button, or beside a control in the card's menu.
    var symbol: String {
        switch action {
        case "review": "sparkle.magnifyingglass"
        case "ask-approval": "person.badge.plus"
        case "bump": "bell.badge"
        case "mark-bumped": "checkmark.circle"
        case "merge": "arrow.triangle.merge"
        case "fix-ci": "wrench.and.screwdriver"
        case "address-feedback": "text.bubble"
        case "start": "play.fill"
        case "approve-plan": "checkmark.circle.fill"
        case "ship": "paperplane.fill"
        case "send-back": "arrow.uturn.backward"
        case "block": "nosign"
        case "resume": "play.fill"
        case "unblock": "play.circle"
        case "open", "open-session": "terminal"
        case "track": "plus.circle"
        case "dismiss": "eye.slash"
        case "close-session": "xmark.circle"
        case "done": "paperplane"
        case "reopen": "arrow.uturn.backward"
        case "delete": "trash"
        case "skip-review": "forward"
        case "require-review": "arrow.uturn.backward"
        case "refresh": "arrow.clockwise"
        default: "arrow.right"
        }
    }

    /// A step's button color: its lane's, or a warning once its request stopped without a result.
    @MainActor var tint: Color {
        if stalled == true { return .boardOrange }
        return switch action {
        case "review": .boardPurple
        case "address-feedback": .boardRed
        case "bump": .boardAmber
        case "merge", "approve-plan", "ship": .boardGreen
        default: .boardBlue
        }
    }
}

extension Turn {
    /// Orange when it's your move, purple while the agent works, amber when it's time to bump people,
    /// blue while waiting on people (<24h), gray while on hold or parked.
    @MainActor var tint: Color {
        switch id {
        case "you": .boardOrange
        case "agent": .boardPurple
        case "bump": .boardAmber
        case "others": .boardBlue
        case "done": .boardGreen
        default: .secondary
        }
    }

    var symbol: String {
        switch id {
        case "you": "hand.raised.fill"
        case "agent": "sparkles"
        case "bump": "bell.badge.fill"
        case "others": "hourglass"
        case "hold", "progress": "pause.circle"
        case "blocked": "nosign"
        case "idle": "moon.zzz.fill"
        case "idea": "lightbulb.fill"
        case "done": "checkmark"
        default: "circle.fill"
        }
    }

    var hint: String {
        switch id {
        case "bump": "Time to bump — waiting on others for 24h+"
        case "hold": "On hold — waiting on something you can't bump"
        default: label
        }
    }
}

/// A task's color, by the hue the server gave it, so its card and its PRs' chips match.
@MainActor func taskColor(_ hue: Int) -> Color {
    let palette = ThemeStore.shared.current.taskHues
    return palette[((hue % palette.count) + palette.count) % palette.count]
}
