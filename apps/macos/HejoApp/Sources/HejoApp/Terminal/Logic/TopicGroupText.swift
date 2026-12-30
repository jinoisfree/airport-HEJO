import Foundation
import HejoCore

/// 줄 앞에 보일 묶음의 이름과 색 이름.
struct TopicGroupLabel: Equatable {
    static let ungrouped = TopicGroupLabel(name: TopicGroupText.ungrouped, colorKey: nil)
    let name: String
    let colorKey: String?
}

enum TopicGroupText {
    static let all = "전체"
    static let ungrouped = "미분류"
    static let nowTitle = "지금 볼 것"
    static let moveTitle = "묶음 옮기기"
    static let editTitle = "묶음 편집"
    static let searchTitle = "이 프로젝트에서 찾기"
    static let nameLimit = 14
    static let moveNote = "직접 옮긴 주제는 자동으로 다시 분류하지 않아요. 고정과 작업 상태도 그대로예요."
    static let editNote = "헤드가 나눈 묶음의 이름과 순서를 바꿀 수 있어요. 처음부터 있던 묶음은 이름을 바꿔도 뜻과 담긴 주제가 그대로예요. 다른 뜻으로 쓰려면 새 묶음을 만드세요."
    static let nameNote = "직접 정한 이름과 순서는 유지해요. \(nameLimit)자까지 쓸 수 있어요."
    static let classifyNote = "누르면 위 주제들의 제목이 헤드의 정리 담당 모델에 전달돼요. 본문과 첨부는 보내지 않아요. 직접 옮긴 주제, 시크릿·고객 주제와 헤드가 관리하지 않는 대화는 빼요. 요청 수는 모델 사정에 따라 늘 수 있어요."

    /// 묶음 이름의 잘못. 서버도 같은 규칙으로 거절한다.
    @MainActor static func nameProblem(_ value: String, groups: [TopicGroup], own: String? = nil) -> String? {
        let name = trimmed(value)
        if name.isEmpty { return "이름을 입력하세요." }
        if name.unicodeScalars.count > nameLimit { return "\(nameLimit)자까지 쓸 수 있어요." }
        let key = TopicGroupDesk.key(name)
        if [all, ungrouped, "고정", nowTitle].contains(where: { TopicGroupDesk.key($0) == key }) { return "묶음 이름으로 쓸 수 없는 말이에요." }
        return groups.contains { $0.id != own && TopicGroupDesk.key($0.name) == key } ? "같은 이름의 묶음이 있어요." : nil
    }

    static func trimmed(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func job(_ job: TopicGroupJob) -> String {
        if job.isRunning { return "지난 주제를 분류하고 있어요. \(job.total)개 중 \(job.processed)개를 봤어요." }
        let result = "\(job.total)개 중 \(job.assigned)개를 묶었어요." + (job.failed > 0 ? " \(job.failed)개는 분류하지 못했어요." : "")
        return job.state == "done" ? "지난 분류를 마쳤어요. \(result)" : "지난 분류가 중간에 멈췄어요. \(result) 이어서 하려면 다시 시작하세요."
    }
}

/// 한 줄에 온전히 들어가는 탭의 자리. '전체'와 고른 탭의 자리를 먼저 비워 두고, 하나가 넘치면 그 뒤도 모두 메뉴로 보낸다.
enum TopicTabFit {
    static func kept(_ widths: [Double], spacing: Double, room: Double, selected: Int) -> Set<Int> {
        guard let first = widths.first else { return [] }
        var kept: Set<Int> = [0]
        var free = room - first
        if selected > 0, widths[selected] + spacing <= free {
            kept.insert(selected)
            free -= widths[selected] + spacing
        }
        for index in widths.indices.dropFirst() where index != selected {
            guard widths[index] + spacing <= free else { break }
            kept.insert(index)
            free -= widths[index] + spacing
        }
        return kept
    }
}
