import Testing
@testable import HejoApp

struct StudioOptionLabelTests {
    @Test func modelLabels() {
        #expect(StudioOptionLabel.model("claude-opus-5-5") == "Opus 5.5")
        #expect(StudioOptionLabel.model("model-example-1") == "model-example-1")
    }

    @Test func reasoningLabels() {
        #expect(StudioOptionLabel.reasoning("xhigh") == "Extra High")
        #expect(StudioOptionLabel.reasoning("custom") == "Custom")
    }
}
