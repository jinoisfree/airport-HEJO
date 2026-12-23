// 번역기 경계. 실제 구현은 Mac 안의 번역(macOS 26 이상, 이미 설치된 언어 자료)만 쓴다.
// 자료를 내려받지 않고 창을 띄우지 않으며 글을 외부 서버로 보내지 않는다.
import Foundation
import Translation

/// 영어 → 한국어 번역기. 시험은 가짜를 넣는다.
protocol SkillTranslating: Sendable {
    /// 지금 이 Mac 안에서 번역할 수 있는가(낮은 macOS, 언어 자료 없음이면 false).
    func isReady() async -> Bool
    /// 받은 글과 같은 개수·순서로 돌려준다. 하나라도 못 하면 던진다.
    func translate(_ texts: [String]) async throws -> [String]
}

enum SkillTranslationFailure: Error { case unavailable, incomplete }

struct SkillDeviceTranslator: SkillTranslating {
    private static let source = Locale.Language(identifier: "en")
    private static let target = Locale.Language(identifier: "ko")

    func isReady() async -> Bool {
        guard #available(macOS 26.0, *) else { return false }
        // `.supported`(내려받으면 되는 상태)는 쓰지 않는다. 내려받기를 요청하지 않기 때문이다.
        return await LanguageAvailability().status(from: Self.source, to: Self.target) == .installed
    }

    func translate(_ texts: [String]) async throws -> [String] {
        guard #available(macOS 26.0, *) else { throw SkillTranslationFailure.unavailable }
        // 설치된 자료만 쓰는 세션이다. 자료가 없으면 내려받지 않고 오류를 던진다.
        let session = TranslationSession(installedSource: Self.source, target: Self.target)
        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
        var output = [String?](repeating: nil, count: texts.count)
        for response in try await session.translations(from: requests) {
            guard let index = response.clientIdentifier.flatMap(Int.init), output.indices.contains(index) else { continue }
            output[index] = response.targetText
        }
        let complete = output.compactMap { $0 }
        guard complete.count == texts.count else { throw SkillTranslationFailure.incomplete }
        return complete
    }
}
