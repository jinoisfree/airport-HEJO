// HEJO v1-1 REQ-HV11-06(갈래 BOARD). 프로젝트 고정과 고정한 프로젝트끼리의 순서(순수 로직 + UserDefaults 저장).
// 고정은 이 Mac의 화면 설정이다(인증 정보·본문이 아니다). 게이트 번호(G1…)는 여기서 정하지 않고 서버 목록 순번을 그대로 쓴다.
import Foundation

/// 고정한 프로젝트 ID 배열(고정한 순서)을 다루는 순수 규칙.
enum ProjectPins {
    /// 한 번에 고정할 수 있는 프로젝트 수.
    static let limit = 3
    /// 3개가 고정돼 있을 때 다른 프로젝트의 `고정`에 붙는 안내.
    static let limitNotice = "고정은 3개까지"
    static let pinTitle = "고정"
    static let unpinTitle = "고정 해제"
    static let moveUpTitle = "위로 이동"
    static let moveDownTitle = "아래로 이동"
    /// 고정 표시(핀 그림)의 도움말·접근성 이름.
    static let pinnedHelp = "고정됨"

    /// 끌어다 놓기로 옮기는 글(앱 밖 글을 놓아도 프로젝트로 읽지 않게 머리말을 붙인다).
    private static let dragPrefix = "hejo-project:"
    static func dragPayload(_ id: String) -> String { dragPrefix + id }
    static func projectID(fromDragPayload payload: String) -> String? {
        guard payload.hasPrefix(dragPrefix) else { return nil }
        let id = String(payload.dropFirst(dragPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// 저장소에서 읽은 값을 쓸 수 있는 모양으로 바꾼다. 배열이 아니면 빈 배열, 글자가 아니거나 빈 칸·겹친 ID는 건너뛰고,
    /// 3개를 넘으면 앞에서 3개까지만 쓴다(깨진 값이어도 앱은 정상 동작한다).
    static func normalized(_ raw: Any?) -> [String] {
        guard let array = raw as? [Any] else { return [] }
        var result: [String] = []
        for case let id as String in array where !id.isEmpty && !result.contains(id) {
            result.append(id)
            if result.count == limit { break }
        }
        return result
    }

    /// 화면 목록 순서: 고정한 프로젝트가 고정한 순서대로 맨 위, 나머지는 서버 순서 그대로.
    /// 아직 목록에 없는(다음 페이지에 있거나 지워진) 고정 ID는 건너뛴다.
    static func sorted<Item>(_ items: [Item], pinned: [String], id: (Item) -> String) -> [Item] {
        guard !pinned.isEmpty else { return items }
        let head = pinned.compactMap { pin in items.first { id($0) == pin } }
        let rest = items.filter { !pinned.contains(id($0)) }
        return head + rest
    }

    /// 이 프로젝트를 고정할 수 있는가(이미 고정됐거나 3개가 차 있으면 아니다).
    static func canPin(_ id: String, in pinned: [String]) -> Bool {
        !pinned.contains(id) && pinned.count < limit
    }

    /// 고정: 맨 뒤(고정한 것 중 마지막)에 더한다. 할 수 없으면 그대로.
    static func pinning(_ id: String, in pinned: [String]) -> [String] {
        canPin(id, in: pinned) && !id.isEmpty ? pinned + [id] : pinned
    }

    /// 고정 해제.
    static func unpinning(_ id: String, in pinned: [String]) -> [String] {
        pinned.filter { $0 != id }
    }

    /// 고정한 프로젝트를 `offset`만큼 옮긴다(-1 위로, +1 아래로). 고정되지 않았거나 끝을 넘으면 그대로.
    static func moving(_ id: String, by offset: Int, in pinned: [String]) -> [String] {
        guard let from = pinned.firstIndex(of: id) else { return pinned }
        let to = from + offset
        guard to >= 0, to < pinned.count, to != from else { return pinned }
        var result = pinned
        result.remove(at: from)
        result.insert(id, at: to)
        return result
    }

    /// 끌어다 놓기: `id`를 `target` 자리로 옮긴다(둘 다 고정돼 있을 때만). 고정되지 않은 쪽이 끼면 그대로.
    static func moving(_ id: String, onto target: String, in pinned: [String]) -> [String] {
        guard let from = pinned.firstIndex(of: id), let to = pinned.firstIndex(of: target) else { return pinned }
        return moving(id, by: to - from, in: pinned)
    }

    /// 위로·아래로 옮길 수 있는가(문맥 메뉴 활성 여부).
    static func canMove(_ id: String, by offset: Int, in pinned: [String]) -> Bool {
        moving(id, by: offset, in: pinned) != pinned
    }

    /// 목록을 끝까지 다 읽은 뒤, 서버에 없는(지워진) 프로젝트 ID를 뺀다.
    static func pruned(_ pinned: [String], existing: Set<String>) -> [String] {
        pinned.filter { existing.contains($0) }
    }
}

/// 고정 목록 저장(UserDefaults 키 `hejo.terminal.pinnedProjects`, 프로젝트 ID의 순서 있는 배열). 비면 키를 지운다.
struct ProjectPinsStore: @unchecked Sendable {
    static let key = "hejo.terminal.pinnedProjects"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 저장된 고정 목록(깨졌거나 3개를 넘으면 `ProjectPins.normalized` 규칙으로 고친 값).
    func load() -> [String] { ProjectPins.normalized(defaults.object(forKey: Self.key)) }

    func save(_ pinned: [String]) {
        let value = ProjectPins.normalized(pinned)
        if value.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(value, forKey: Self.key) }
    }
}
