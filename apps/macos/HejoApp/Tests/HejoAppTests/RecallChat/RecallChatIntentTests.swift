import Testing
@testable import HejoApp

struct RecallChatIntentTests {
    @Test(arguments: [
        "클로드기억 기억해",
        "이거 전에 클로드랑 얘기했던 건데 기억해 둬",
        "앞으로 나랑 이야기할 때 이 내용도 참고해",
        "클로드에서 가져왔어. 기존 기억에 합쳐줘",
        "다음 대화에도 이 내용을 반영해 주세요!",
        "이 기록을 메모리에 추가해 줘."
    ])
    func requestsRetention(text: String) {
        #expect(RecallChatIntent.classify(text, recent: []) == .remember)
    }

    @Test func handoffNeedsAnActiveRequest() {
        let handoff = "지난번에 얘기했던 자료야"
        let request = "클로드에서 한 대화를 네 기억으로 옮기고 싶어"
        #expect(RecallChatIntent.classify(handoff, recent: [request]) == .remember)
        #expect(RecallChatIntent.classify(handoff, recent: ["클로드 기억을 가져올게"]) == .remember)
        #expect(RecallChatIntent.classify(handoff, recent: ["클로드 기억을 가져와 줘"]) == .remember)
        #expect(RecallChatIntent.classify(handoff, recent: []) == .clarify)
        for interruption in ["취소할게", "오늘 날씨 어때", "클로드에서 한 대화를 기억해?", "파일만 요약해 줘"] {
            #expect(RecallChatIntent.classify(handoff, recent: [request, interruption]) == .clarify)
        }
        for unrelated in ["", "클로드 대화", "자료야", "지난번에는 기억해 줬어", "두 파일을 합쳐줘"] {
            #expect(RecallChatIntent.classify(unrelated, recent: [request]) == .clarify)
        }
    }

    @Test(arguments: [
        "기억하지 마", "기억에 넣지 말아 줘", "저장하면 안 돼. 기억해 둬",
        "“이걸 기억해 둬”", "기억해 줘라고 했어", "> 이거 기억해",
        "이 대화 기억해？", "기억해 줄 수 있어?", "기억해. 아니, 저장하지 마",
        "기억하지 말고 요약만 해줘", "요약만 해. 기억해 줘"
    ])
    func rejectsIndirectOrConflictingInstructions(text: String) {
        #expect(RecallChatIntent.classify(text, recent: ["클로드 기억을 가져와 줘"]) == .reject)
    }

    @Test(arguments: ["기억 파일 요약만 해줘", "이 대화 분석해 줘", "이 자료를 읽어 줘"])
    func analysisDoesNotImplyRetention(text: String) {
        #expect(RecallChatIntent.classify(text, recent: ["클로드 기억을 가져와 줘"]) == .analyze)
    }
}
