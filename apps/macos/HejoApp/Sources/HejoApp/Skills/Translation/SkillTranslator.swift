// 번역기 경계. 실제 구현은 Mac 안의 번역(macOS 26 이상, 이미 설치된 언어 자료)만 쓴다.
// 자료를 내려받지 않고 창을 띄우지 않으며 글을 외부 서버로 보내지 않는다.
import Foundation
import Translation

/// 한 언어를 한국어로 옮기는 자료의 상태.
enum SkillTranslationAvailability: Sendable {
    case installed
    /// 사용자가 Mac 설정에서 받으면 쓸 수 있다.
    case missing
    /// 이 Mac에서는 쓸 수 없다(macOS 26 미만이거나 지원하지 않는 짝).
    case unsupported
}

/// 영어·중국어·일본어 → 한국어 번역기. 시험은 가짜를 넣는다.
protocol SkillTranslating: Sendable {
    func availability(of language: SkillSourceLanguage) async -> SkillTranslationAvailability
    /// 모두 `language`로 쓴 글을 받아 같은 개수·순서로 돌려준다. 하나라도 못 하면 던진다.
    func translate(_ texts: [String], from language: SkillSourceLanguage) async throws -> [String]
}

enum SkillTranslationFailure: Error { case unavailable, incomplete }

struct SkillDeviceTranslator: SkillTranslating {
    private static let target = Locale.Language(identifier: "ko")

    func availability(of language: SkillSourceLanguage) async -> SkillTranslationAvailability {
        guard #available(macOS 26.0, *) else { return .unsupported }
        switch await LanguageAvailability().status(from: Locale.Language(identifier: language.rawValue), to: Self.target) {
        case .installed: return .installed
        // 내려받으면 되는 상태다. 여기서 내려받기를 요청하지는 않는다.
        case .supported: return .missing
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func translate(_ texts: [String], from language: SkillSourceLanguage) async throws -> [String] {
        guard #available(macOS 26.0, *) else { throw SkillTranslationFailure.unavailable }
        // 설치된 자료만 쓰는 세션이다. 자료가 없으면 내려받지 않고 오류를 던진다.
        let session = TranslationSession(installedSource: Locale.Language(identifier: language.rawValue), target: Self.target)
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
