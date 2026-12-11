import AppKit
import Foundation
@testable import Relay
import Testing

@Suite("TerminalLinkSupport")
struct TerminalLinkSupportTests {
    // MARK: - Wrapped URL Expansion

    @Test
    func `expands parenthesized multi-line wrapped URL from line 1`() {
        let lines = [
            " 1. Click the build link",
            "    (https://example.com/builds/run?env=prod&queue=builds&job=ReleaseBuild&payload=eyJhY2N",
            "    vdW50IjoiMTIzNDU2Nzg5MDEyIiwiZW52IjoicHJvZCIsInJlcG8iOiJhY21lL2FwaSIsInJlZiI6Im1haW4i",
            "    LCJ0YXJnZXQiOiJ1cy1lYXN0LTEifQ==) and hit Start",
            "    Build for acme/api#5071 (https://github.com/acme/api/pull/5071).",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 32,
            statusTopRows: 1,
        )

        let fragment = "https://example.com/builds/run?env=prod&queue=builds&job=ReleaseBuild&payload=eyJhY2N"
        let expanded = WrappedURLExpander.expand(
            fragment: fragment,
            in: snapshot,
            preferredViewportCell: (row: 2, column: 10),
        )

        #expect(
            expanded
                == "https://example.com/builds/run?env=prod&queue=builds&job=ReleaseBuild&payload=eyJhY2NvdW50IjoiMTIzNDU2Nzg5MDEyIiwiZW52IjoicHJvZCIsInJlcG8iOiJhY21lL2FwaSIsInJlZiI6Im1haW4iLCJ0YXJnZXQiOiJ1cy1lYXN0LTEifQ==",
        )
    }

    @Test
    func `clicking continuation lines 2 and 3 resolves the full wrapped URL`() {
        let lines = [
            " 1. Click the build link",
            "    (https://example.com/builds/run?env=prod&queue=builds&job=ReleaseBuild&payload=eyJhY2N",
            "    vdW50IjoiMTIzNDU2Nzg5MDEyIiwiZW52IjoicHJvZCIsInJlcG8iOiJhY21lL2FwaSIsInJlZiI6Im1haW4i",
            "    LCJ0YXJnZXQiOiJ1cy1lYXN0LTEifQ==) and hit Start",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 32,
            statusTopRows: 1,
        )
        let expected = "https://example.com/builds/run?env=prod&queue=builds&job=ReleaseBuild&payload=eyJhY2NvdW50IjoiMTIzNDU2Nzg5MDEyIiwiZW52IjoicHJvZCIsInJlcG8iOiJhY21lL2FwaSIsInJlZiI6Im1haW4iLCJ0YXJnZXQiOiJ1cy1lYXN0LTEifQ=="

        // Viewport row 3 = pane row 2 (continuation line 1), viewport row 4 = pane row 3 (final line).
        #expect(WrappedURLExpander.url(atViewportRow: 3, column: 15, in: snapshot) == expected)
        #expect(WrappedURLExpander.url(atViewportRow: 4, column: 20, in: snapshot) == expected)
        // Clicking prose after the closing ')' on the final line does NOT trigger the URL.
        #expect(WrappedURLExpander.url(atViewportRow: 4, column: 42, in: snapshot) == nil)
    }

    @Test
    func `expands bare hard-wrapped URL without parentheses`() {
        let line1 = "  https://example.com/very/long/path/segment/that/reaches/all/the/way/to/the/right/edge/col95aa"
        let line2 = "  /continued/query?token=abcdef123456."
        let snapshot = PaneSnapshot(
            lines: [line1, line2],
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 20,
            statusTopRows: 1,
        )

        let fragment = "https://example.com/very/long/path/segment/that/reaches/all/the/way/to/the/right/edge/col95aa"
        let expanded = WrappedURLExpander.expand(fragment: fragment, in: snapshot)

        #expect(expanded == fragment + "/continued/query?token=abcdef123456")
    }

    @Test
    func `expands wrapped URL inside a box-drawn tool frame`() {
        let lines = [
            "╭─── Output ──────────────────────────────────────────────────────────────────────────────────╮",
            "│ https://example.com/api/v1/auth/authorize?client_id=acme&redirect_uri=https://localhost:808 │",
            "│ 0/callback&scope=read+write                                                                 │",
            "╰─────────────────────────────────────────────────────────────────────────────────────────────╯",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 20,
            statusTopRows: 1,
        )

        let fragment = "https://example.com/api/v1/auth/authorize?client_id=acme&redirect_uri=https://localhost:808"
        let expanded = WrappedURLExpander.expand(fragment: fragment, in: snapshot)
        #expect(expanded == fragment + "0/callback&scope=read+write")
        #expect(WrappedURLExpander.url(atViewportRow: 3, column: 10, in: snapshot) == fragment + "0/callback&scope=read+write")
    }

    @Test
    func `does not join a short non-wrapped URL with the next line`() {
        let lines = [
            "See https://example.com/docs",
            "next line is ordinary prose",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 20,
            statusTopRows: 1,
        )

        let expanded = WrappedURLExpander.expand(fragment: "https://example.com/docs", in: snapshot)
        #expect(expanded == "https://example.com/docs")
        #expect(WrappedURLExpander.url(atViewportRow: 2, column: 2, in: snapshot) == nil)
    }

    @Test
    func `does not join a bare URL ending near the edge with wrapped prose on the next line`() {
        let shortWordLines = [
            "Check the migration notes at https://example.com/docs/guides/getting-started/overview-page",
            "for more details.",
        ]
        let longWordLines = [
            "Check the migration notes at https://example.com/docs/guides/getting-started/overview-page",
            "documentation for details.",
        ]
        let url = "https://example.com/docs/guides/getting-started/overview-page"
        #expect(shortWordLines[0].count == 90)

        for lines in [shortWordLines, longWordLines] {
            let snapshot = PaneSnapshot(
                lines: lines,
                paneTop: 0,
                paneLeft: 0,
                paneWidth: 96,
                paneHeight: 20,
                statusTopRows: 1,
            )
            #expect(WrappedURLExpander.expand(fragment: url, in: snapshot) == url)
            #expect(WrappedURLExpander.url(atViewportRow: 2, column: 1, in: snapshot) == nil)
        }
    }

    @Test
    func `does not join two consecutive URLs on separate lines`() {
        let line1 = "https://example.com/first/url/that/fills/almost/the/entire/row/width/right/to/column/ninetyfive"
        let line2 = "https://example.com/second/url"
        let snapshot = PaneSnapshot(
            lines: [line1, line2],
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 20,
            statusTopRows: 1,
        )

        #expect(WrappedURLExpander.expand(fragment: line1, in: snapshot) == line1)
    }

    @Test
    func `preserves balanced parentheses inside URLs while stripping outer closing paren`() {
        let lines = [
            "Read (https://en.wikipedia.org/wiki/Terminal_emulator_(Unix)) for background.",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 96,
            paneHeight: 20,
            statusTopRows: 1,
        )

        let url = WrappedURLExpander.url(atViewportRow: 1, column: 20, in: snapshot)
        #expect(url == "https://en.wikipedia.org/wiki/Terminal_emulator_(Unix)")
    }

    @Test
    func `expands parenthesized URL wrapped narrower than a wide terminal`() {
        // E.g. 180-column window where markdown prose wraps at column 100.
        let lines = [
            "    (https://example.com/workflow?a=11111111111111111111111111111111111111111111111111111111",
            "    2222222222222222222222222222222222222222222222222222222222222222222222222222222222222222",
            "    333333333333333) done",
        ]
        let snapshot = PaneSnapshot(
            lines: lines,
            paneTop: 0,
            paneLeft: 0,
            paneWidth: 180,
            paneHeight: 40,
            statusTopRows: 1,
        )
        let fragment = "https://example.com/workflow?a=11111111111111111111111111111111111111111111111111111111"
        let expanded = WrappedURLExpander.expand(fragment: fragment, in: snapshot)
        #expect(
            expanded
                == "https://example.com/workflow?a=111111111111111111111111111111111111111111111111111111112222222222222222222222222222222222222222222222222222222222222222222222222222222222222222333333333333333",
        )
    }

    // MARK: - PaneSnapshot Parsing

    @Test
    func `parses combined tmux geometry and capture-pane output`() {
        let raw = "0 0 96 32 1 %7 12\nfirst line\nsecond line\n"
        let snapshot = PaneSnapshot.parse(tmuxOutput: raw)
        #expect(
            snapshot
                == PaneSnapshot(
                    lines: ["first line", "second line"],
                    paneTop: 0,
                    paneLeft: 0,
                    paneWidth: 96,
                    paneHeight: 32,
                    statusTopRows: 1,
                    ompPaneID: "%7",
                    scrollOffset: 12,
                ),
        )
        #expect(snapshot?.paneCoordinate(forViewportRow: 0, column: 5) == nil)
        #expect(snapshot?.paneCoordinate(forViewportRow: 1, column: 5)?.row == 0)
        #expect(snapshot?.paneCoordinate(forViewportRow: 2, column: 5)?.row == 1)
    }

    // MARK: - Cmd-Click Link Bypass Modifiers

    @Test
    @MainActor
    func `injects Shift only when Command is held without Control or Option`() {
        #expect(RelayTerminalView.linkBypassModifiers(for: .command) == [.command, .shift])
        #expect(RelayTerminalView.linkBypassModifiers(for: [.command, .shift]) == [.command, .shift])
        #expect(RelayTerminalView.linkBypassModifiers(for: [.command, .option]) == [.command, .option])
        #expect(RelayTerminalView.linkBypassModifiers(for: [.command, .control]) == [.command, .control])
        #expect(RelayTerminalView.linkBypassModifiers(for: .shift) == .shift)
        #expect(RelayTerminalView.linkBypassModifiers(for: []) == [])
    }
}
