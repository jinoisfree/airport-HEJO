import Foundation

/// 단독 재조회만 앱에서 처리한다. 복합 작업과 인용은 원문 그대로 전송한다.
struct BrowserPreviewRequest {
    let past: Bool

    init?(_ text: String) {
        var body = text.filter { !$0.isWhitespace }
        while let last = body.last, ".?!".contains(last) { body.removeLast() }
        let pattern = /^(아까보던|아까|이전|마지막|방금보던|방금)?(브라우저화면|브라우저|보던화면|화면)[을를]?(다시)?(띄워|띄워줘|띄워주세요|보여줘|보여주세요|열어줘)$/
        guard let match = body.wholeMatch(of: pattern) else { return nil }
        let (_, prefix, target, again, verb) = match.output
        guard target != "화면" || prefix != nil else { return nil }
        if target == "브라우저", prefix == nil, again == nil, verb == "열어줘" { return nil }
        past = prefix != nil || target == "보던화면"
    }
}
