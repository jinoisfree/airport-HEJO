import Foundation
import SwiftUI

@testable import HejoApp

/// 시험이 쓰는 속성 목록 덤프와 시안 원문.
enum MarkdownTestSupport {
    static let theme = MarkdownTheme.dark
    static let bodySize = MarkdownMetrics.referenceBodySize

    static func styled(_ runs: [MarkdownInline], _ role: MarkdownTextRole = .body, theme: MarkdownTheme = MarkdownTestSupport.theme) -> AttributedString {
        MarkdownStyler.attributed(runs, role: role, bodySize: bodySize, theme: theme)
    }

    /// 한 줄 글 → 조각 속성 목록(`글자|크기|b|i|m|#색|…`).
    static func inline(_ text: String, _ role: MarkdownTextRole = .body, theme: MarkdownTheme = MarkdownTestSupport.theme) -> [String] {
        MarkdownStyler.describe(styled(MarkdownInlineParser.parse(text), role, theme: theme))
    }

    /// 문서 전체 → 블록별 속성 목록(스냅숏 비교용 문자열).
    static func dump(_ source: String, streaming: Bool = false, theme: MarkdownTheme = MarkdownTestSupport.theme) -> String {
        var out: [String] = []
        func lines(_ title: String, _ runs: [MarkdownInline], _ role: MarkdownTextRole = .body) {
            out.append(title + " " + MarkdownStyler.describe(styled(runs, role, theme: theme)).joined(separator: " ¦ "))
        }
        for block in MarkdownParser.parse(source, streaming: streaming) {
            switch block {
            case .heading(let level, let content): lines("H\(level)", content, .heading(level))
            case .paragraph(let runs): lines("P", runs)
            case .plain(let text): out.append("PLAIN \(text.count)")
            case .list(let items):
                for item in items {
                    let marker: String
                    switch item.marker {
                    case .bullet: marker = "•"
                    case .number(let n): marker = "\(n)."
                    case .check(let done): marker = done ? "☑" : "☐"
                    }
                    lines("LI\(item.depth) \(marker)", item.content)
                }
            case .quote(let meta, let quoteLines):
                if let meta { lines("Q.meta", meta, .meta) }
                for line in quoteLines { lines("Q", line, .quote) }
            case .callout(let kind, let calloutLines):
                for line in calloutLines { lines("CALLOUT.\(kind.rawValue)", line, .callout(kind)) }
            case .code(let language, let text, let closed):
                out.append("CODE[\(language ?? "-")\(closed ? "" : " open")] " + text.replacingOccurrences(of: "\n", with: "⏎"))
            case .table(let table):
                out.append("TABLE align=" + table.alignments.map { "\($0)" }.joined(separator: ","))
                lines("TH", table.header.flatMap { $0 + [MarkdownInline(text: "|")] }, .tableHeader)
                for row in table.rows { lines("TR", row.flatMap { $0 + [MarkdownInline(text: "|")] }, .tableCell) }
            case .rule: out.append("RULE")
            }
        }
        return out.joined(separator: "\n")
    }

    /// markdown-mock.html 왼쪽(NOW) 원문 예시(HTML 엔티티 `&gt;`는 `>`로 푼 것).
    static let mockRaw = """
    # 가장 최근 DM: 새로 온 건 없어

    방금 다시 조회했는데 아까와 같아. 가장 최근 건은 여전히 `taimi_liu`이고, 12/11 08:17에 우리가 답장한 게 마지막이야. 그 뒤로 고객이 보낸 글은 없어.

    **답장 대기 중 (2건, 아직 초안 안 씀)**
    - `kingmanwong_424`: 12/10 20:50 "Wanna ask at last did the festival get held?" (남은 시간 5.9시간)
    - `o8._.ee`: 12/10 18:47 글 없는 메시지 (남은 시간 3.9시간)

    **taimi_liu 마지막 오간 글**
    > 우리 (12/11 08:17): 안녕하세요 플로웨이브입니다.
    >
    > 아버님 일로 많이 놀라고 경황이 없으실 텐데 마음이…
    """

    /// 시안 오른쪽의 "그 밖의 서식 예"를 원문으로 옮긴 것(11개 서식 전부).
    static let mockExtras = """
    ### 그 밖의 서식 예

    **굵게** · *기울임* · <u>밑줄</u> · ~~취소선~~ · <span color="빨강">빨강</span> <span color="주황">주황</span> <span color="초록">초록</span> <span color="파랑">파랑</span> <span color="보라">보라</span>

    1. 순서 목록
      - 들여쓴 하위 항목
    2. 두 번째

    [x] 예약 확인
    [ ] 환불 안내

    | 고객 | 마지막 글 | 상태 |
    | --- | --- | --- |
    | `taimi_liu` | 12/11 08:17 | <span color="초록">답함</span> |
    | `kingmanwong_424` | 12/10 20:50 | <span color="주황">대기</span> |

    ```bash
    hermes profile list
    ```

    > [!주의] 24시간이 지나면 톡톡으로 답할 수 없어요.

    @흑우 HJ001 [링크](https://example.com/a)
    """
}
