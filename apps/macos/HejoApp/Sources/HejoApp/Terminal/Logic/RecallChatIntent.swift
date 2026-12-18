import Foundation

/// 헤드 대화의 사용자 발화만 받는다. 첨부 이름이나 본문은 요청의 근거가 아니다.
enum RecallChatIntent: Equatable {
    case remember, analyze, reject, clarify

    // 기기에서만 판정한다. 응답은 화면을 고르는 데만 쓰며 전송 승인을 대신하지 않는다.
    @MainActor
    static func interpret(_ text: String, recent: [String],
                          infer: @MainActor (String) async -> String?) async -> Self {
        let initial = classify(text, recent: recent)
        guard initial == .clarify, !Task.isCancelled, (1...600).contains(text.count),
              let data = try? JSONEncoder().encode(["prior": recent.suffix(2).map { String($0.prefix(300)) },
                                                    "current": [text]]) else { return initial }
        switch await infer(String(decoding: data, as: UTF8.self))?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "SAVE": return .remember
        case "ONCE": return .analyze
        case "DENY": return .reject
        default: return .clarify
        }
    }

    static func classify(_ text: String, recent: [String]) -> Self {
        let current = Utterance(text)
        guard !current.excluded else { return .reject }
        if current.analysis {
            return current.retention ? .reject : .analyze
        }
        if current.retention { return .remember }

        // 자료를 건네는 말은 바로 앞의 가져오기 요청과 이어질 때만 해석한다.
        // 화제가 바뀌거나 취소한 뒤 더 오래된 요청을 다시 찾지 않는다.
        guard current.handoff, let last = recent.last else { return .clarify }
        let prior = Utterance(last)
        guard !prior.excluded, !prior.analysis, prior.importRequest else { return .clarify }
        return .remember
    }

    private struct Utterance {
        let words: String

        init(_ text: String) {
            words = text.precomposedStringWithCompatibilityMapping.lowercased()
                .filter { !$0.isWhitespace }
                .trimmingCharacters(in: CharacterSet(charactersIn: ".!~"))
        }

        var excluded: Bool {
            words.contains(/["'“”‘’「」『』`>?]/)
                || words.contains(/(라고|라는|다는말|다면서|예시|예문|인용|어떻게|가능해|할수있|줄수있|해도돼|혹시)/)
                || words.contains(/(지[는도]?(마|말|않)|말아|말고|말자|금지|취소|철회|안돼|안해|필요없|빼줘|잊어|삭제|지워)/)
                || words.contains(/(안|못)(기억|저장|합쳐|반영|참고|넣어)/)
        }

        var analysis: Bool {
            words.contains(/(요약|분석|정리|검토|번역|읽어|살펴봐)/)
        }

        var retention: Bool {
            let request = words.replacing(/(줘요?|주세요|세요|요)$/, with: "")
                .replacing(/(둬|놔|두어|두)$/, with: "")
            if request.hasSuffix("기억해") { return true }
            let future = words.contains(/(앞으로|이후|다음|계속|나중|향후|매번|항상)/)
            let memory = words.contains(/(기억|메모리|장기저장)/)
            if future && request.contains(/(참고해|반영해|활용해|기준으로삼아|참조해|사용해|써)$/) { return true }
            return memory && request.contains(/(저장해|추가해|넣어|담아|합쳐|더해|남겨|새겨|반영해|통합해|병합해|등록해)$/)
        }

        var handoff: Bool {
            words.contains(/(지난|저번|전에|아까|말한|얘기한|이야기한|그때|그파일|그자료)/)
                && words.contains(/(자료|파일|기록|내용|대화|첨부|내역|보낼게|보냈어)/)
                && words.contains(/(야|이야|예요|이에요|입니다|어|게|다)$/)
        }

        var importRequest: Bool {
            let source = words.contains(/(클로드|claude|대화|자료|파일|내역|기록|첨부)/)
            guard source else { return false }
            if retention { return true }
            guard words.contains(/(기억|메모리)/) else { return false }
            return words.contains(/(가져오|옮기|불러오|넣|합치|추가하|반영하|저장하|기억하)(고싶어요?|으?려고해?|자|고싶다)$/)
                || words.contains(/(가져와|옮겨|불러와)(줘|주세요)?$/)
                || words.contains(/(가져올|옮길|불러올|넣을|합칠|추가할|반영할|저장할)(게|거야|예정이야)$/)
        }
    }
}
