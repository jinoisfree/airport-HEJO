import HejoCore
import Testing
@testable import HejoApp

struct StudioOptionLabelTests {
    @Test func modelLabels() {
        #expect(StudioOptionLabel.model("claude-opus-5-5", among: []) == "Opus 5.5")
        #expect(StudioOptionLabel.model("model-example-1", among: []) == "model-example-1")
    }

    @Test func aliasUsesDevelopmentModels() {
        let sources = ["sonnet", "claude-sonnet-5-5"].map { ModelRef(provider: "", id: $0) }
        #expect(StudioOptionLabel.model("sonnet", among: sources) == "Sonnet 5.5")
        #expect(StudioOptionLabel.model("sonnet", among: []) == "Sonnet")
    }

    @Test func reasoningLabels() {
        #expect(StudioOptionLabel.reasoning("xhigh") == "Extra High")
        #expect(StudioOptionLabel.reasoning("custom") == "Custom")
    }
}
