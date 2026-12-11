@testable import Relay
import Testing

@MainActor
struct ReviewTextTests {
    @Test func `intent keeps its revision separate from the proposal`() throws {
        let pr = "https://github.com/acme-co/app.web/pull/42"
        let body = "Save drafts offline.\n\n- **Risk:** Different devices can disagree."
        let target = try #require(IntentReference("\(pr) · a123456789\n\n\(body)"))
        #expect(String(target.link.characters) == "acme-co/app.web #42")
        #expect(target.link.link?.absoluteString == pr)
        #expect(target.commit == "a123456789")
        #expect(target.brief == body)
        #expect(IntentReference("\(pr)\n\n\(body)") == nil)
        #expect(IntentReference("Related: \(pr) · a123456789\n\n\(body)") == nil)
    }

    @Test func `emoji can replace a bullet but not a step number or a link`() {
        let items = MarkdownBlock.parse("- ⚙️ **How:** First save locally.\n- 3 devices\n- [🔎](https://example.org) Check\n\n1. 🔄 Sync").map(\.reviewItem)
        #expect(items.compactMap(\.marker) == ["⚙️", "•", "•", "1."])
        #expect(items.map { String($0.content.characters) } == ["How: First save locally.", "3 devices", "🔎 Check", "🔄 Sync"])
    }

    @Test func `only short standalone prose gets called out`() throws {
        let note = MarkdownBlock.parse("**Drafts** now work offline.\n\n- **Checked:** Restarted offline.\n- Still saved.")
        #expect(note.map(\.isShortLead) == [true, false, false])
        #expect(note.compactMap(\.marker) == ["•", "•"])
        for text in ["> Quoted feedback", "1. Roll out", "# Background", "First line\nSecond line", String(repeating: "details ", count: 30)] {
            let first = try #require(MarkdownBlock.parse(text).first)
            #expect(!first.isShortLead)
        }
    }
}
