// 10단계 추가 7 갈래 R: 채팅 마크다운 렌더러. 글자만 그린다(HTML·스크립트 실행 없음, 웹 보기 없음).
// 서식 11종 목록과 규칙은 docs/changes/hejo-v1/handoff.md '10단계 추가 7' 1번, 시안은 markdown-mock.html.
import Foundation

/// 글자 색 이름. 원문은 `<span color="빨강">`(기존 hejo 5색과 같은 이름).
enum MarkdownColorName: String, CaseIterable, Hashable, Sendable {
    case red = "빨강"
    case orange = "주황"
    case green = "초록"
    case blue = "파랑"
    case purple = "보라"
}

/// 본문 속 칩. `@직원`은 직원 이름 조각(`@` 제외), 편명은 `HJ001` 꼴 전체 코드.
enum MarkdownChip: Hashable, Sendable {
    case mention(String)
    case flight(String)

    /// 칩에 보이는 글자.
    var label: String {
        switch self {
        case .mention(let name): return "@" + name
        case .flight(let code): return code
        }
    }
}

/// 한 줄 안의 같은 서식 조각(평평한 목록). 중첩 서식은 겹쳐 적용된 플래그로 풀려 있다.
struct MarkdownInline: Hashable, Sendable {
    var text: String
    var bold = false
    var italic = false
    var strike = false
    var underline = false
    var code = false
    var color: MarkdownColorName?
    /// http(s) 링크만 들어온다.
    var link: URL?
    var chip: MarkdownChip?
    /// 나타나는 중인 글자의 투명도(1 = 선명). 파서는 늘 1로 둔다.
    var alpha: Double = 1

    /// 화면에 그려지는 글자. 그리는 쪽(`MarkdownStyler`)과 그려진 글자를 견주는 쪽(`PushNoticeTarget`)이 함께 쓴다.
    var drawn: String { chip?.label ?? text }
}

enum MarkdownListMarker: Hashable, Sendable {
    case bullet
    case number(Int)
    /// `[ ]`(false)·`[x]`(true).
    case check(Bool)
}

struct MarkdownListItem: Hashable, Sendable {
    var marker: MarkdownListMarker
    /// 0, 1, 2(그 이상은 2로 모은다).
    var depth: Int
    /// 둘째 줄부터는 `\n`으로 이어진다.
    var content: [MarkdownInline]
}

enum MarkdownCalloutKind: String, Hashable, Sendable {
    case caution = "주의"
    case note = "참고"
    case done = "완료"

    /// 상자 제목 글자(굵게 칠한다).
    var title: String {
        switch self {
        case .caution: return "⚠ 주의"
        case .note: return "ⓘ 참고"
        case .done: return "✓ 완료"
        }
    }
}

enum MarkdownColumnAlignment: Hashable, Sendable {
    case leading, center, trailing
}

struct MarkdownTable: Hashable, Sendable {
    var header: [[MarkdownInline]]
    var alignments: [MarkdownColumnAlignment]
    var rows: [[[MarkdownInline]]]
}

enum MarkdownBlock: Hashable, Sendable {
    /// 수준 1–3.
    case heading(level: Int, content: [MarkdownInline])
    case paragraph([MarkdownInline])
    case list([MarkdownListItem])
    /// `meta`: 첫 줄이 `누가 · 언제:` 꼴일 때 작게 그리는 머리 줄.
    case quote(meta: [MarkdownInline]?, lines: [[MarkdownInline]])
    case callout(MarkdownCalloutKind, lines: [[MarkdownInline]])
    /// `closed == false`는 스트리밍 중 닫히지 않은 코드 블록(끝까지 코드).
    case code(language: String?, text: String, closed: Bool)
    case table(MarkdownTable)
    case rule
    /// 20,000자 이상 등 서식 없이 그릴 글.
    case plain(String)
}
