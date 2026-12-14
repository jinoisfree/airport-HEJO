import Testing

@testable import HejoApp

@Suite struct FinanceAgentPickerTests {
    @Test func equalDisplayNamesKeepDistinctProfiles() {
        let choices = [
            ["profile": "first", "name": "모아"],
            ["profile": "second", "name": "모아"]
        ].compactMap(FinanceAgentChoice.init)
        #expect(choices.map(\.id) == ["first", "second"])
        #expect(choices.map(\.name) == ["모아", "모아"])
    }

    @Test func emptyProfileIsReservedForUnassignment() {
        #expect(FinanceAgentChoice(["name": "모아"]) == nil)
        #expect(FinanceAgentChoice(["profile": "", "name": "모아"]) == nil)
        #expect(FinanceAgentChoice(["profile": "first", "name": " "])?.name == "first")
    }
}
