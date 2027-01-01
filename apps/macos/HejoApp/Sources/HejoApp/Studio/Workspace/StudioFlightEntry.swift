import Foundation
import HejoCore

/// seq는 갱신을 따라가는 키다. 시각 없는 항목은 서버가 준 자리에 남기고 사진은 원문 시각을 쓴다.
struct StudioFlightEntry: Identifiable {
    let row: StudioChatRow
    let date: Date?
    let startsDay: Bool
    var id: Int { row.id }

    // 질문 카드에 글 번호가 없으므로 같은 질문을 담은 가장 최근 팀장 글만 표시한다.
    static func waitingIDs(in rows: ArraySlice<Self>, requests: [StudioDevQuestionRequest]) -> Set<Int> {
        var ids: Set<Int> = []
        for request in requests where request.kind == "question" {
            for item in request.questions {
                let question = item.question.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !question.isEmpty else { continue }
                if let match = rows.last(where: {
                    guard case .lead(_, "lead", let text) = $0.row else { return false }
                    return text.contains(question)
                }) {
                    ids.insert(match.id)
                }
            }
        }
        return ids
    }

    struct Notice: Identifiable {
        let id: Int
        let date: Date?
        let text: String
    }
    private(set) var group: [Notice] = []
    private var requiresAttention = false

    var notice: String? {
        switch row {
        case .relay(let item): item.summary
        case .event(_, "notification", let text), .event(_, "error", let text): text
        default: nil
        }
    }

    // 구형 relay에는 알림 종류가 없다. 실패·결정 안내는 본문으로도 확인해 묶음 밖에 둔다.
    private var canGroup: Bool {
        guard let notice, !requiresAttention else { return false }
        if case .event(_, "error", _) = row { return false }
        let words = ["실패", "오류", "못", "막혀", "않았", "중단", "거부", "거절", "멈", "취소", "허용", "확인해", "권한", "허락", "승인",
                     "대기", "기다", "질문", "답변", "선택", "카드", "푸시 준비", "요청이", "필요", "주세요", "?",
                     "error", "fail", "blocked", "permission", "waiting", "question", "approval"]
        return !words.contains { notice.localizedCaseInsensitiveContains($0) }
    }

    private static func grouped(_ rows: [Self]) -> [Self] {
        var result: [Self] = []
        var start = 0
        while start < rows.count {
            var end = start + 1
            if rows[start].canGroup {
                while end < rows.count, !rows[end].startsDay, rows[end].canGroup { end += 1 }
            }
            if end - start >= 3 {
                var first = rows[start]
                first.group = rows[start..<end].map {
                    Notice(id: $0.id, date: $0.date, text: $0.notice ?? "")
                }
                result.append(first)
            } else {
                result.append(contentsOf: rows[start..<end])
            }
            start = end
        }
        return result
    }

    private static let headPrefix = "[헤드가 대신 쓴 지시]\n"

    func displayText(_ source: String) -> String {
        guard case .lead(_, "user", _) = row, source.hasPrefix(Self.headPrefix) else { return source }
        return String(source.dropFirst(Self.headPrefix.count))
    }

    static func preview(_ text: String, limit: Int) -> String {
        String(text.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func entries(_ items: [StudioDevTimelineItem]) -> [Self] {
        var times: [Int: Date] = [:]
        var protectedIDs: Set<Int> = []
        let calendar = Calendar.current
        for item in items {
            if let status = item.status, !["", "done", "success", "completed"].contains(status.lowercased()) {
                protectedIDs.insert(item.seq)
            }
            guard let at = item.at else { continue }
            times[item.seq] = (try? Date(at, strategy: .iso8601)) ??
                (try? Date(at, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        // 계약 6절에 따라 늦게 관측된 글이 뒤에 올 수 있다. 같은 시각은 원래 순서를 지킨다.
        let dated = items.compactMap { item in times[item.seq].map { ($0, item) } }
        var ordered = dated.sorted { $0.0 < $1.0 }.makeIterator()
        let chronological = items.map { item in
            times[item.seq] == nil ? item : ordered.next()?.1 ?? item
        }
        var previous: Date?
        let rows = StudioWorkspaceModel.leadRows(chronological).map { row in
            let date = times[row.id < 0 ? -1 - row.id : row.id]
            var starts = false
            if let date {
                starts = previous.map { !calendar.isDate($0, inSameDayAs: date) } ?? true
                previous = date
            }
            return Self(row: row, date: date, startsDay: starts, requiresAttention: protectedIDs.contains(row.id))
        }
        return grouped(rows)
    }

    static func needsFold(_ text: String) -> Bool {
        let preview = text.prefix(181)
        return preview.count > 180 || preview.filter(\.isNewline).count >= 4
    }

    var label: String {
        switch row {
        case .lead(_, "user", let body):
            // lead.from_head가 붙이는 첫 줄은 표시 전용이다. 권한 판정에는 쓰지 않는다.
            return body.hasPrefix(Self.headPrefix) ? "헤드 지시" : "나"
        case .lead: return "팀장"
        case .fromLead: return "팀장 → Paseo"
        case .fromPaseoApp: return "나 · Paseo 앱에서"
        case .relay, .event: return "자동 알림"
        case .instruction: return "자동 지시"
        case .card: return "결정과 보고"
        case .photos: return "첨부 사진"
        case .tools: return "도구 기록"
        case .reasoning: return "생각"
        case .paseo, .message: return "Paseo"
        }
    }
}

enum StudioFlightAction: Equatable {
    case card(Int), push, missing

    static func route(attention: String?, items: [StudioDevTimelineItem]) -> Self? {
        guard let attention else { return nil }
        let kinds: [String]
        switch attention {
        case "start": kinds = ["mode-picker"]
        case "review": kinds = ["follow-up-wait", "executor-picker", "mode-picker"]
        case "push": kinds = ["push-approval"]
        default: return .missing
        }
        if let target = items.last(where: { $0.kind == "card" && kinds.contains($0.card?.kind ?? "") }) {
            return .card(target.seq)
        }
        return attention == "push" ? .push : .missing
    }
}
