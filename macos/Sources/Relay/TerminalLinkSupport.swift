import AppKit
import Foundation
import GhosttyTerminal

// MARK: - Terminal View with Cmd-Click Link Bypass & Cursor Feedback

/// `TerminalView` subclass that makes plain `Cmd+Hover` and `Cmd+Click` open links even while
/// tmux captures the mouse (`set -g mouse on`), switches the cursor to a pointing hand while
/// hovering a link, and falls back to wrapped-URL lookup when clicking continuation lines.
@MainActor
final class RelayTerminalView: TerminalView {
    /// Set by `SessionsTerminalController` from `TerminalViewState.onHoverLink`.
    var isHoveringLink = false {
        didSet {
            guard isHoveringLink != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            if isPointerInsideBounds {
                (isHoveringLink ? NSCursor.pointingHand : NSCursor.iBeam).set()
            }
        }
    }

    var onClearHoverLink: (() -> Void)?
    var onCommandClickFallback: ((_ surfacePoint: CGPoint, _ scale: CGFloat) -> Void)?

    /// Marked true when Ghostty fires `onOpenURL` during the current click so `mouseUp`
    /// only runs the wrapped-continuation fallback if Ghostty found no link on its own.
    var didOpenURLDuringClick = false

    /// Surface-space point (top-left origin, in view points) of the most recent Cmd+Click,
    /// used to disambiguate which row on screen was clicked when expanding wrapped URLs.
    private(set) var lastCommandClickPoint: (point: CGPoint, scale: CGFloat)?

    private var commandClickDownLocalPoint: CGPoint?

    /// Returns modifier flags with `.shift` injected whenever `.command` is held alone (without
    /// `.control` or `.option`). Because tmux has `mouse on`, Ghostty otherwise strips Command
    /// (xterm mouse reporting has no Command bit) and forwards a bare click to tmux. Relay sets
    /// `mouse-shift-capture = never`, so adding Shift lets Ghostty handle Cmd+Hover and Cmd+Click
    /// locally to highlight and open links without requiring the user to hold Shift.
    static func linkBypassModifiers(for flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        let relevant = flags.intersection([.command, .control, .option])
        return relevant == .command ? flags.union(.shift) : flags
    }

    private var isPointerInsideBounds: Bool {
        guard let window else { return false }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(local)
    }

    private func adjustedMouseEvent(_ event: NSEvent) -> NSEvent {
        let nextFlags = Self.linkBypassModifiers(for: event.modifierFlags)
        guard nextFlags != event.modifierFlags else { return event }
        return NSEvent.mouseEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: nextFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            eventNumber: event.eventNumber,
            clickCount: event.clickCount,
            pressure: event.pressure,
        ) ?? event
    }

    private func topLeftSurfacePoint(for localPoint: CGPoint) -> CGPoint {
        CGPoint(x: localPoint.x, y: isFlipped ? localPoint.y : bounds.height - localPoint.y)
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isHoveringLink ? .pointingHand : .iBeam)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: adjustedMouseEvent(event))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if isHoveringLink {
            isHoveringLink = false
            onClearHoverLink?()
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let loc = window.mouseLocationOutsideOfEventStream
        let local = convert(loc, from: nil)
        if bounds.contains(local) {
            // Re-send the current pointer position with updated modifiers so link highlighting,
            // cursor shape, and the hover URL pill appear immediately when pressing/releasing Cmd.
            let nextFlags = Self.linkBypassModifiers(for: event.modifierFlags)
            if let move = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: loc,
                modifierFlags: nextFlags,
                timestamp: event.timestamp,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0,
            ) {
                super.mouseMoved(with: move)
            }
        } else if isHoveringLink {
            isHoveringLink = false
            onClearHoverLink?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let isCommandOnly = event.modifierFlags.intersection([.command, .control, .option]) == .command
        if isCommandOnly {
            let local = convert(event.locationInWindow, from: nil)
            commandClickDownLocalPoint = local
            didOpenURLDuringClick = false
            lastCommandClickPoint = (topLeftSurfacePoint(for: local), currentBackingScale)
        } else {
            commandClickDownLocalPoint = nil
            lastCommandClickPoint = nil
        }
        super.mouseDown(with: adjustedMouseEvent(event))
    }

    override func mouseUp(with event: NSEvent) {
        let downLocal = commandClickDownLocalPoint
        commandClickDownLocalPoint = nil
        let isCommandOnly = event.modifierFlags.intersection([.command, .control, .option]) == .command
        let upLocal = convert(event.locationInWindow, from: nil)
        if isCommandOnly {
            lastCommandClickPoint = (topLeftSurfacePoint(for: upLocal), currentBackingScale)
        }

        super.mouseUp(with: adjustedMouseEvent(event))

        if isCommandOnly,
           !didOpenURLDuringClick,
           let downLocal,
           hypot(upLocal.x - downLocal.x, upLocal.y - downLocal.y) <= 6
        {
            onCommandClickFallback?(topLeftSurfacePoint(for: upLocal), currentBackingScale)
        }
    }
}

// MARK: - Tmux Active Pane Snapshot

/// Visible text and geometry of the active tmux pane, used to stitch hard-wrapped plain-text URLs.
struct PaneSnapshot: Sendable, Equatable {
    let lines: [String]
    let paneTop: Int
    let paneLeft: Int
    let paneWidth: Int
    let paneHeight: Int
    let statusTopRows: Int
    var ompPaneID: String? = nil
    var scrollOffset = 0

    /// Translates a terminal viewport `(row, column)` to active-pane coordinates, or `nil` if outside.
    func paneCoordinate(forViewportRow row: Int, column: Int) -> (row: Int, column: Int)? {
        let paneRow = row - statusTopRows - paneTop
        let paneCol = column - paneLeft
        guard paneRow >= 0, paneRow < min(paneHeight, lines.count),
              paneCol >= 0, paneCol < paneWidth
        else { return nil }
        return (paneRow, paneCol)
    }

    /// Parses the combined output of `tmux display-message -p '<geometry>' \; capture-pane -p`.
    static func parse(tmuxOutput: String) -> PaneSnapshot? {
        var allLines = tmuxOutput.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if allLines.last == "" {
            allLines.removeLast()
        }
        guard let header = allLines.first else { return nil }
        let fields = header.split(separator: " ")
        let parts = fields.prefix(5).compactMap { Int($0) }
        guard parts.count == 5, fields.count == 7, let offset = Int(fields[6]) else { return nil }
        let paneLines = Array(allLines.dropFirst())
        return PaneSnapshot(
            lines: paneLines,
            paneTop: parts[0],
            paneLeft: parts[1],
            paneWidth: parts[2],
            paneHeight: parts[3],
            statusTopRows: parts[4],
            ompPaneID: fields[5].hasPrefix("%") ? String(fields[5]) : nil,
            scrollOffset: offset,
        )
    }
}

enum TmuxPaneCapture {
    private static let candidates = [
        "/opt/homebrew/bin/tmux",
        "/usr/local/bin/tmux",
        "/usr/bin/tmux",
    ]

    /// Captures the active pane's visible text and geometry from Relay's tmux server in one call.
    static func captureActivePane(timeout: TimeInterval = 0.4) -> PaneSnapshot? {
        let env = ProcessInfo.processInfo.environment
        let socket = (env["RELAY_TMUX_SOCKET"].flatMap { $0.isEmpty ? nil : $0 }) ?? "relay"
        let fm = FileManager.default
        let executable = candidates.first { fm.isExecutableFile(atPath: $0) } ?? "/usr/bin/env"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        var args: [String] = []
        if executable == "/usr/bin/env" {
            args.append("tmux")
        }
        let geometry = "#{pane_top} #{pane_left} #{pane_width} #{pane_height} #{?#{==:#{status},off},0,#{?#{==:#{status-position},top},1,0}}"
        let format = geometry + " #{?#{==:#{pane_current_command},omp},#{pane_id},-} #{?scroll_position,#{scroll_position},0}"
        // capture-pane numbers history backwards from the live screen. Ask tmux to expand
        // both bounds against the current scroll position before reading the viewport.
        let history = "capture-pane -p -S -#{scroll_position} -E #{e|-:#{e|-:#{pane_height},1},#{scroll_position}}"
        args.append(contentsOf: ["-L", socket, "display-message", "-p", format, ";",
                                 "if-shell", "-F", "#{scroll_position}", "run-shell -C '\(history)'", "capture-pane -p"])
        process.arguments = args
        guard let text = output(of: process, timeout: timeout) else { return nil }
        return PaneSnapshot.parse(tmuxOutput: text)
    }

    static func recoverLink(paneID: String, row: Int, column: Int, expectedLine: String) -> String? {
        struct Link: Decodable { let line: String; let url: String }
        let process = Process()
        let binary = RelayTerminalCommand.resolveRelayBinary(from: ProcessInfo.processInfo.environment)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [binary, "terminal-link", paneID, String(row), String(column)]
        guard let text = output(of: process, timeout: 2),
              let link = try? JSONDecoder().decode(Link.self, from: Data(text.utf8)),
              link.line == expectedLine else { return nil }
        return link.url
    }

    private static func output(of process: Process, timeout: TimeInterval) -> String? {
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        // Read stdout on a background queue with a short bounded wait so a slow or missing tmux
        // server can never stall UI interaction.
        final class OutputBox: @unchecked Sendable {
            var data = Data()
        }
        let box = OutputBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            done.signal()
        }

        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0,
              let text = String(data: box.data, encoding: .utf8)
        else { return nil }
        return text
    }
}

// MARK: - Hard-Wrapped Plain-Text URL Reconstruction

/// Reconstructs full URLs that TUI programs (like omp) hard-wrap across indented lines or box
/// frames. Because hard-wrapped rows carry no terminal soft-wrap marker, Ghostty's plain-text
/// URL detector otherwise truncates them at the first visual line break.
enum WrappedURLExpander {
    private static let boxBorders: Set<Character> = ["│", "┃", "║"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?"]
    private static let hardStopDelimiters: Set<Character> = ["\"", "'", "`", "<", ">"]
    private static let matchingOpener: [Character: Character] = [")": "(", "]": "[", "}": "{"]
    private static let enclosingCloserForOpener: [Character: Character] = [
        "(": ")",
        "[": "]",
        "<": ">",
        "\"": "\"",
        "'": "'",
        "`": "`",
    ]
    private static let maxContinuationLines = 20

    struct URLMatch: Equatable {
        struct Span: Equatable {
            let row: Int
            let startCol: Int
            let endCol: Int
        }

        let url: String
        let spans: [Span]
    }

    /// Expands a single-line plain-text URL `fragment` if it hard-wraps onto subsequent lines in `snapshot`.
    static func expand(
        fragment: String,
        in snapshot: PaneSnapshot,
        preferredViewportCell: (row: Int, column: Int)? = nil,
    ) -> String {
        guard isHTTPURLPrefix(fragment) else { return fragment }

        if let preferred = preferredViewportCell,
           let coord = snapshot.paneCoordinate(forViewportRow: preferred.row, column: preferred.column)
        {
            // Check the exact clicked row first, then adjacent rows (±1) for sub-cell rounding.
            for delta in [0, -1, 1] {
                let row = coord.row + delta
                guard row >= 0, row < snapshot.lines.count else { continue }
                if let match = expandFragment(fragment, onRow: row, in: snapshot) {
                    return match.url
                }
            }
        }

        // Fallback: search visible rows from bottom to top (most recent output first) for an occurrence
        // that actually wraps, else return the original fragment unchanged.
        for row in stride(from: snapshot.lines.count - 1, through: 0, by: -1) {
            if let match = expandFragment(fragment, onRow: row, in: snapshot), match.url.count > fragment.count {
                return match.url
            }
        }
        return fragment
    }

    /// Returns the complete URL covering `(viewportRow, column)` when clicking on any line
    /// (including wrapped continuation lines 2..N) of a hard-wrapped `http(s)://` URL.
    static func url(atViewportRow viewportRow: Int, column: Int, in snapshot: PaneSnapshot) -> String? {
        guard let coord = snapshot.paneCoordinate(forViewportRow: viewportRow, column: column) else {
            return nil
        }
        let clickedChars = Array(snapshot.lines[coord.row])
        guard coord.column < clickedChars.count, !clickedChars[coord.column].isWhitespace else {
            return nil
        }

        let minRow = max(0, coord.row - maxContinuationLines)
        for row in stride(from: coord.row, through: minRow, by: -1) {
            for startCol in httpSchemeStarts(in: snapshot.lines[row]) {
                guard let match = stitchURL(startingAtRow: row, startCol: startCol, in: snapshot) else {
                    continue
                }
                if match.spans.contains(where: { $0.row == coord.row && coord.column >= $0.startCol && coord.column < $0.endCol }) {
                    return match.url
                }
            }
        }
        return nil
    }

    // MARK: - Core Stitching

    private static func expandFragment(_ fragment: String, onRow row: Int, in snapshot: PaneSnapshot) -> URLMatch? {
        let line = snapshot.lines[row]
        guard let range = line.range(of: fragment) else { return nil }
        let startCol = line.distance(from: line.startIndex, to: range.lowerBound)
        guard let match = stitchURL(startingAtRow: row, startCol: startCol, in: snapshot),
              match.url.hasPrefix(fragment)
        else { return nil }
        return match
    }

    private struct LineLayout {
        let chars: [Character]
        /// Index of a leading box border (`│`) if present at the left edge of the line.
        let leftBorderCol: Int?
        /// Index of a trailing box border (`│`) if present at the right edge of the line.
        let rightBorderCol: Int?
        /// Exclusive index of the last non-whitespace content character before any right border.
        let contentEnd: Int
    }

    private static func analyzeLine(_ line: String) -> LineLayout {
        let chars = Array(line)
        var rightEnd = chars.count
        while rightEnd > 0, chars[rightEnd - 1].isWhitespace {
            rightEnd -= 1
        }
        var rightBorderCol: Int?
        if rightEnd > 0, boxBorders.contains(chars[rightEnd - 1]) {
            rightBorderCol = rightEnd - 1
            rightEnd -= 1
            while rightEnd > 0, chars[rightEnd - 1].isWhitespace {
                rightEnd -= 1
            }
        }

        var leftStart = 0
        while leftStart < rightEnd, chars[leftStart].isWhitespace {
            leftStart += 1
        }
        var leftBorderCol: Int?
        if leftStart < rightEnd, boxBorders.contains(chars[leftStart]) {
            leftBorderCol = leftStart
        }

        return LineLayout(
            chars: chars,
            leftBorderCol: leftBorderCol,
            rightBorderCol: rightBorderCol,
            contentEnd: rightEnd,
        )
    }

    private static func stitchURL(startingAtRow startRow: Int, startCol: Int, in snapshot: PaneSnapshot) -> URLMatch? {
        let firstLayout = analyzeLine(snapshot.lines[startRow])
        guard startCol < firstLayout.contentEnd else { return nil }

        let openerChar: Character? = startCol > 0 ? firstLayout.chars[startCol - 1] : nil
        let enclosingCloser = openerChar.flatMap { enclosingCloserForOpener[$0] }
        let startIndent = startCol - (openerChar != nil && enclosingCloser != nil ? 1 : 0)

        var accumulated = ""
        var spans: [URLMatch.Span] = []
        var sawEnclosingCloser = false

        let firstScan = scanURLSegment(
            in: firstLayout,
            from: startCol,
            accumulatedSoFar: accumulated,
            enclosingCloser: enclosingCloser,
        )
        guard !firstScan.segment.isEmpty else { return nil }
        accumulated += firstScan.segment
        spans.append(.init(row: startRow, startCol: startCol, endCol: firstScan.endCol))
        if firstScan.hitEnclosingCloser {
            sawEnclosingCloser = true
        }

        var prevLayout = firstLayout
        var prevEndCol = firstScan.endCol
        var row = startRow + 1

        while !sawEnclosingCloser,
              row < snapshot.lines.count,
              row - startRow <= maxContinuationLines,
              prevEndCol == prevLayout.contentEnd
        {
            let nextLayout = analyzeLine(snapshot.lines[row])
            guard let contStart = continuationStartColumn(
                in: nextLayout,
                expectingLeftBorder: firstLayout.leftBorderCol != nil,
            ) else { break }

            let nextTail = String(nextLayout.chars[contStart ..< nextLayout.contentEnd])
            if nextTail.isEmpty || startsNewItemOrURL(nextTail, enclosingCloser: enclosingCloser) {
                break
            }

            let canWrap = lineReachedWrapEdge(
                endCol: prevEndCol,
                layout: prevLayout,
                paneWidth: snapshot.paneWidth,
                unclosedEnclosing: enclosingCloser != nil && !sawEnclosingCloser,
                startIndent: startIndent,
                continuationIndent: contStart,
                nextLineText: nextTail,
                enclosingCloser: enclosingCloser,
            )
            guard canWrap else { break }

            let scan = scanURLSegment(
                in: nextLayout,
                from: contStart,
                accumulatedSoFar: accumulated,
                enclosingCloser: enclosingCloser,
            )
            guard !scan.segment.isEmpty else { break }
            accumulated += scan.segment
            spans.append(.init(row: row, startCol: contStart, endCol: scan.endCol))
            if scan.hitEnclosingCloser {
                sawEnclosingCloser = true
            }

            prevLayout = nextLayout
            prevEndCol = scan.endCol
            row += 1
        }

        let cleaned = trimTrailingURLNoise(accumulated)
        guard isValidHTTPURL(cleaned) else { return nil }

        // Adjust the last span's endCol if trailing punctuation was trimmed.
        let trimmedCount = accumulated.count - cleaned.count
        if trimmedCount > 0, let last = spans.last {
            let adjustedEnd = max(last.startCol, last.endCol - trimmedCount)
            spans[spans.count - 1] = .init(row: last.row, startCol: last.startCol, endCol: adjustedEnd)
        }

        return URLMatch(url: cleaned, spans: spans)
    }

    private struct SegmentScan {
        let segment: String
        let endCol: Int
        let hitEnclosingCloser: Bool
    }

    private static func scanURLSegment(
        in layout: LineLayout,
        from startCol: Int,
        accumulatedSoFar: String,
        enclosingCloser: Character?,
    ) -> SegmentScan {
        var idx = startCol
        var segment = ""
        var hitCloser = false

        while idx < layout.contentEnd {
            let ch = layout.chars[idx]
            if ch.isWhitespace || boxBorders.contains(ch) {
                break
            }
            if hardStopDelimiters.contains(ch) {
                if ch == enclosingCloser {
                    hitCloser = true
                }
                break
            }
            if let opener = matchingOpener[ch] {
                let combined = accumulatedSoFar + segment
                let opens = combined.filter { $0 == opener }.count
                let closes = combined.filter { $0 == ch }.count
                if closes >= opens {
                    if ch == enclosingCloser {
                        hitCloser = true
                    }
                    break
                }
            }
            segment.append(ch)
            idx += 1
        }

        return SegmentScan(segment: segment, endCol: idx, hitEnclosingCloser: hitCloser)
    }

    private static func continuationStartColumn(in layout: LineLayout, expectingLeftBorder: Bool) -> Int? {
        var col = 0
        if expectingLeftBorder {
            guard let leftBorder = layout.leftBorderCol else { return nil }
            col = leftBorder + 1
        } else if layout.leftBorderCol != nil {
            // A standalone line outside a box shouldn't jump into a bordered box.
            return nil
        }

        while col < layout.contentEnd, layout.chars[col].isWhitespace {
            col += 1
        }
        return col < layout.contentEnd ? col : nil
    }

    private static func lineReachedWrapEdge(
        endCol: Int,
        layout: LineLayout,
        paneWidth: Int,
        unclosedEnclosing: Bool,
        startIndent: Int,
        continuationIndent: Int,
        nextLineText: String,
        enclosingCloser: Character?,
    ) -> Bool {
        if let rightBorder = layout.rightBorderCol {
            // Inside a bordered box (`│ ... │`), wrapped text reaches within a couple cells of the border.
            if rightBorder - endCol <= 2 {
                return true
            }
        }

        // A hard-wrapped bare URL fills right up to the pane's wrap margin; requiring it to
        // reach within 2 columns of `paneWidth` avoids joining word-wrapped prose after a URL.
        let wrapThreshold = max(32, paneWidth - 2)
        if endCol >= wrapThreshold {
            return true
        }

        // Handle wide terminals where the TUI wraps prose narrower than `paneWidth` (e.g. a
        // parenthesized link `(https://...)` indented to the same column and carrying its closer).
        if unclosedEnclosing,
           let closer = enclosingCloser,
           abs(continuationIndent - startIndent) <= 2
        {
            let firstToken = nextLineText.prefix { !$0.isWhitespace }
            if firstToken.contains(closer) || (continuationIndent + firstToken.count >= endCol - 4) {
                return true
            }
        }

        return false
    }

    private static func startsNewItemOrURL(_ text: String, enclosingCloser: Character?) -> Bool {
        if text.hasPrefix("http://") || text.hasPrefix("https://") {
            return true
        }
        for prefix in ["- ", "* ", "• ", "> ", "# ", "╭", "╰", "├", "─"] {
            if text.hasPrefix(prefix) { return true }
        }
        // Numbered list marker like "2. " or "10) " (not a numeric URL suffix closing `(...)`).
        let digits = text.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let afterDigits = text.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || (enclosingCloser != ")" && afterDigits.hasPrefix(") ")) {
                return true
            }
        }
        return false
    }

    private static func trimTrailingURLNoise(_ raw: String) -> String {
        var result = raw
        while let last = result.last {
            if trailingPunctuation.contains(last) {
                result.removeLast()
                continue
            }
            if let opener = matchingOpener[last] {
                let opens = result.filter { $0 == opener }.count
                let closes = result.filter { $0 == last }.count
                if closes > opens {
                    result.removeLast()
                    continue
                }
            }
            break
        }
        return result
    }

    private static func httpSchemeStarts(in line: String) -> [Int] {
        var results: [Int] = []
        var searchStart = line.startIndex
        while searchStart < line.endIndex {
            let nextHTTP = line.range(of: "http://", range: searchStart ..< line.endIndex)
            let nextHTTPS = line.range(of: "https://", range: searchStart ..< line.endIndex)
            let chosen: Range<String.Index>?
            switch (nextHTTP, nextHTTPS) {
            case let (a?, b?): chosen = a.lowerBound < b.lowerBound ? a : b
            case let (a?, nil): chosen = a
            case let (nil, b?): chosen = b
            case (nil, nil): chosen = nil
            }
            guard let range = chosen else { break }
            results.append(line.distance(from: line.startIndex, to: range.lowerBound))
            searchStart = range.upperBound
        }
        return results
    }

    private static func isHTTPURLPrefix(_ value: String) -> Bool {
        value.hasPrefix("http://") || value.hasPrefix("https://")
    }

    private static func isValidHTTPURL(_ value: String) -> Bool {
        guard isHTTPURLPrefix(value),
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else { return false }
        return true
    }
}
