import Testing

@testable import HejoApp

@Suite struct ReasoningNameTests {
    @Test func displaysReasoningNames() {
        for (value, expected) in [
            ("none", "추론 끔"), ("minimal", "Minimal"), ("low", "Low"), ("medium", "Medium"),
            ("high", "High"), ("xhigh", "Extra High"), ("max", "Max"), ("ultra", "Ultra"),
            ("High", "High"), ("XHIGH", "Extra High"), ("NONE", "추론 끔"), ("HIGH", "High"),
            ("otherLevel", "OtherLevel"), ("", ""),
        ] {
            #expect(ReasoningName.display(value) == expected)
        }
    }
}
