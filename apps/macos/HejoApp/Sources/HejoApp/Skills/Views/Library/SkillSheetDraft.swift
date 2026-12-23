// 새로 만들기·고치기·가르치기 창이 들고 있는 글과 그 판정(잠금 이유, 쓰던 글 여부).
// 창의 화면만 이 값을 갖는다. 모델은 저장을 누를 때 넘겨받은 것만 본다.
import Foundation

struct SkillSheetDraft: Equatable {
    /// Hermes 한도(`tools/skill_manager_tool.py`의 MAX_NAME_LENGTH·MAX_DESCRIPTION_LENGTH·MAX_SKILL_CONTENT_CHARS).
    static let nameLimit = 64
    static let descriptionLimit = 1_024
    static let bodyLimit = 100_000
    /// Hermes 이름 규칙(`VALID_NAME_RE = ^[a-z0-9][a-z0-9._-]*$`)을 풀어 쓴 안내.
    static let nameRule = "영어 소문자나 숫자로 시작하고, 소문자·숫자·-·_·. 만 쓸 수 있어요"

    var create = SkillCreateDraft()
    var edit = ""
    var teach = SkillTeachDraft()

    /// 고치기: 칸을 처음 채운 원문. 쓰던 글이 있는지는 이 값과 견준다.
    private(set) var editBaseline = ""
    private(set) var editFilled = false
    /// 모델에 마지막으로 알린 값.
    private(set) var reportedDirty = false

    // MARK: 원문 받기

    /// 고치기 원문이 처음 도착했을 때만 칸을 채운다. 그 뒤에 온 값이나 이미 쓴 글은 덮지 않는다.
    mutating func receive(_ state: SkillSheetState) {
        guard case .edit = state.kind, !editFilled, state.loadPhase == .ready, !state.original.isEmpty else { return }
        editFilled = true
        editBaseline = state.original
        if edit.isEmpty { edit = state.original }
    }

    // MARK: 쓰던 글

    func isDirty(_ kind: SkillSheetState.Kind) -> Bool {
        switch kind {
        case .create: !create.isEmpty
        case .edit: edit != editBaseline
        case .teach: teach != SkillTeachDraft()
        }
    }

    /// 쓰던 글 여부가 바뀌었으면 새 값을 돌려준다. 같으면 `nil`(같은 값을 거듭 알리지 않는다).
    mutating func dirtyChange(_ kind: SkillSheetState.Kind) -> Bool? {
        let now = isDirty(kind)
        guard now != reportedDirty else { return nil }
        reportedDirty = now
        return now
    }

    // MARK: 잠금 이유

    /// Python `len`과 같게 유니코드 글자 단위로 센다.
    static func count(_ text: String) -> Int { text.unicodeScalars.count }

    static func over(_ text: String, limit: Int) -> Int { max(0, count(text) - limit) }

    static func isValidName(_ name: String) -> Bool {
        func plain(_ scalar: Unicode.Scalar) -> Bool {
            // a-z, 0-9
            (97...122).contains(scalar.value) || (48...57).contains(scalar.value)
        }
        guard let first = name.unicodeScalars.first, plain(first) else { return false }
        return name.unicodeScalars.dropFirst().allSatisfy { plain($0) || $0 == "." || $0 == "_" || $0 == "-" }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 이름 칸 아래에 보일 오류(비어 있을 때는 재촉하지 않는다).
    var nameError: String? {
        let name = Self.trimmed(create.name)
        guard !name.isEmpty else { return nil }
        let extra = Self.over(name, limit: Self.nameLimit)
        if extra > 0 { return "이름이 \(extra)자 넘었어요" }
        return Self.isValidName(name) ? nil : "이름은 " + Self.nameRule
    }

    var categoryError: String? {
        let category = Self.trimmed(create.category)
        guard !category.isEmpty else { return nil }
        let extra = Self.over(category, limit: Self.nameLimit)
        if extra > 0 { return "분류가 \(extra)자 넘었어요" }
        return Self.isValidName(category) ? nil : "분류는 " + Self.nameRule
    }

    /// 저장·채우기 버튼을 잠그는 이유. 누를 수 있으면 `nil`.
    func lockReason(_ kind: SkillSheetState.Kind) -> String? {
        switch kind {
        case .create:
            if Self.trimmed(create.name).isEmpty { return "이름을 적어 주세요" }
            if let nameError { return nameError }
            let description = Self.trimmed(create.description)
            if description.isEmpty { return "설명을 적어 주세요" }
            let extraDescription = Self.over(description, limit: Self.descriptionLimit)
            if extraDescription > 0 { return "설명이 \(extraDescription)자 넘었어요" }
            if let categoryError { return categoryError }
            if Self.trimmed(create.body).isEmpty { return "본문을 적어 주세요" }
            let extraBody = Self.over(create.body, limit: Self.bodyLimit)
            return extraBody > 0 ? "본문이 \(extraBody)자 넘었어요" : nil
        case .edit:
            if Self.trimmed(edit).isEmpty { return "내용을 적어 주세요" }
            let extra = Self.over(edit, limit: Self.bodyLimit)
            if extra > 0 { return "내용이 \(extra)자 넘었어요" }
            return edit == editBaseline ? "고친 내용이 없어요" : nil
        case .teach:
            return teach.isEmpty ? "폴더, 주소, 글 가운데 하나는 넣어 주세요" : nil
        }
    }

    // MARK: 넘길 값

    /// 이름·설명·분류는 앞뒤 공백만 떼고 본문은 그대로 넘긴다.
    var createPayload: SkillCreateDraft {
        SkillCreateDraft(name: Self.trimmed(create.name), description: Self.trimmed(create.description),
                         category: Self.trimmed(create.category), body: create.body)
    }

    var teachPayload: SkillTeachDraft {
        SkillTeachDraft(folder: Self.trimmed(teach.folder), address: Self.trimmed(teach.address), text: teach.text)
    }
}
