@testable import Relay
import Testing

struct TaskModelTests {
    private let current = TaskModelState(session: "a", status: "idle", model: "acme/one", thinkingLevel: "high")

    @Test func `don't start a handoff for an unchanged model or an effort adjustment`() {
        let option = ModelOption(selector: "acme/one", name: "One", provider: "acme", thinkingLevels: ["high", "low"])
        #expect(current.change(to: option, level: "high") == nil)
        #expect(current.change(to: option, level: "low")?.needsHandoff == false)
    }

    @Test func `switching to a model without thinking drops the previous effort`() throws {
        let option = ModelOption(selector: "acme/two", name: "Two", provider: "acme", thinkingLevels: [])
        let change = try #require(current.change(to: option, level: "high"))
        #expect(change.needsHandoff)
        #expect(change.thinkingLevel == nil)
    }
}
