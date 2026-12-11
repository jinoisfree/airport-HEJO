import AppKit
import SwiftUI

/// 본문 속 칩·링크를 눌렀을 때의 효과(controls.md R1). 칩은 직원 정보·주제로, `http(s)` 링크는 기본 브라우저로 간다.
/// 칩은 `hejo-chip` 주소를 링크 속성으로 달고 있어서(SwiftUI `Text` 링크 누르기), 누르면 이 함수가 가른다.
@MainActor
struct MarkdownLinkRouter {
    /// `@직원` 칩. 인자는 `@`를 뺀 이름 조각.
    var onMention: (String) -> Void
    /// 편명 칩. 인자는 `HJ001` 꼴 전체 코드.
    var onFlight: (String) -> Void
    /// 링크 열기(기본: 기본 브라우저). 시험은 대역을 주입한다.
    var open: (URL) -> Void

    nonisolated static let chipScheme = "hejo-chip"

    nonisolated static func url(for chip: MarkdownChip) -> URL {
        var components = URLComponents()
        components.scheme = chipScheme
        switch chip {
        case .mention(let name): components.host = "mention"; components.queryItems = [URLQueryItem(name: "v", value: name)]
        case .flight(let code): components.host = "flight"; components.queryItems = [URLQueryItem(name: "v", value: code)]
        }
        return components.url ?? URL(fileURLWithPath: "/")
    }

    nonisolated static func chip(from url: URL) -> MarkdownChip? {
        guard url.scheme == chipScheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "v" })?.value, !value.isEmpty else { return nil }
        switch components.host {
        case "mention": return .mention(value)
        case "flight": return .flight(value)
        default: return nil
        }
    }

    /// 눌린 주소를 처리한다. 처리했으면 true. `http(s)` 밖의 스킴은 열지 않는다.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        if let chip = Self.chip(from: url) { press(chip); return true }
        guard MarkdownInlineParser.webURL(url.absoluteString) != nil else { return false }
        open(url)
        return true
    }

    /// 칩 누르기(R1 효과): 멘션이면 `onMention`, 편명이면 `onFlight`.
    func press(_ chip: MarkdownChip) {
        switch chip {
        case .mention(let name): onMention(name)
        case .flight(let code): onFlight(code)
        }
    }
}
