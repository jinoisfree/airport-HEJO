// 상세 화면의 판정: 어떤 버튼이 있고, 무엇을 보내며, 왜 누를 수 없는가. 화면은 이 값만 그린다.
// 화면에서 떼어 둔 이유: 상태마다 맞는 버튼과 글을 창 없이 시험하려고.
import Foundation
import HejoCore

/// 누를 수 있는 것 하나. `action`이 없으면 누를 수 없고 `reason`을 보인다.
struct SkillDetailControl: Equatable {
    let id: String
    let title: String
    var action: SkillMarketAction?
    /// 누를 수 없는 이유. 도움말과 화면에 보인다.
    var reason: String?
    var busy = false
}

enum SkillDetailTone: Equatable { case plain, ok, caution, bad }

enum SkillDetailPlan {
    /// 버튼이 일을 넘기는 하나뿐인 길.
    @MainActor static func press(_ control: SkillDetailControl, _ send: SkillSend) {
        if let action = control.action { send(action) }
    }

    // MARK: 탑승권 머리

    struct Stub: Equatable {
        let label: String
        let word: String
        let tone: SkillDetailTone
    }

    static func stub(_ state: SkillDetailState) -> Stub {
        guard let scan = state.scan else {
            // 직원의 기존 스킬은 검사 대상이 아니라 어디서 왔는지를 적는다.
            switch state.item.origin {
            case .bundled: return Stub(label: "구분", word: "기본", tone: .plain)
            case .agent: return Stub(label: "구분", word: "익힘", tone: .plain)
            case .external: return Stub(label: "구분", word: "외부", tone: .plain)
            case .hub: return Stub(label: "구분", word: "장터", tone: .plain)
            }
        }
        switch scan {
        case .notScanned, .failed: return Stub(label: "보안", word: "검사 전", tone: .plain)
        case .scanning: return Stub(label: "보안", word: "검사 중", tone: .plain)
        case .safe: return Stub(label: "보안", word: "안전", tone: .ok)
        case .caution: return Stub(label: "보안", word: "주의", tone: .caution)
        case .blocked: return Stub(label: "보안", word: "차단", tone: .bad)
        }
    }

    /// `설치됨` 도장: 그 직원의 스킬 목록에 있는 스킬.
    static func isInstalled(_ item: SkillItem) -> Bool {
        item.enabled != nil || item.mark == .installed || item.mark == .disabled
    }

    static func code(_ item: SkillItem) -> String { item.identifier ?? item.name }

    // MARK: 아래 큰 버튼

    struct Primary: Equatable {
        /// 버튼 위에 적는 한 줄.
        var note: String?
        var control: SkillDetailControl
    }

    static let primaryID = "skill.detail.primary"

    static func primary(_ state: SkillDetailState) -> Primary {
        let item = state.item
        func go(_ title: String, _ action: SkillMarketAction, note: String? = nil) -> Primary {
            Primary(note: note, control: SkillDetailControl(id: primaryID, title: title, action: action))
        }
        func wait(_ title: String, _ reason: String) -> Primary {
            Primary(note: reason, control: SkillDetailControl(id: primaryID, title: title, reason: reason, busy: true))
        }
        switch state.primary {
        case .install:
            return go("\(state.staff.name)에게 설치", .install(itemID: item.id))
        case .installing:
            return wait("설치하는 중", "설치가 끝날 때까지 기다려 주세요.")
        case .checking:
            return wait("확인 중", "연결이 끊겨 설치 결과를 확인하고 있어요.")
        case .ready:
            return go("새 대화에서 써 보기", .tryInNewTopic, note: "새 대화부터 쓸 수 있어요.")
        case .enable:
            return go("켜기", .setEnabled(itemID: item.id, true), note: "설치했지만 꺼져 있어요.")
        case .recheck(let reason):
            return go("다시 확인", .recheckInstall, note: reason)
        case .retry(let reason):
            return go("다시 설치", .install(itemID: item.id), note: reason)
        case .disabled(let reason):
            // 누를 수 없는 버튼 자리에 이유를 그대로 적는다.
            return Primary(note: nil, control: SkillDetailControl(id: primaryID, title: reason, reason: reason))
        }
    }

    /// 제거 버튼. 제거할 수 없으면 `nil`이고 화면은 `removeBlockedReason`을 적는다.
    static func remove(_ state: SkillDetailState) -> SkillDetailControl? {
        guard state.canRemove else { return nil }
        let id = "skill.detail.remove"
        if state.removing {
            return SkillDetailControl(id: id, title: "제거하는 중", reason: "제거가 끝날 때까지 기다려 주세요.", busy: true)
        }
        return SkillDetailControl(id: id, title: state.removeArmed ? "한 번 더 누르면 제거" : "제거", action: .remove)
    }

    static func skillTool(_ state: SkillDetailState) -> SkillDetailControl? {
        guard state.skillToolOff else { return nil }
        return SkillDetailControl(id: "skill.detail.tool.enable", title: "스킬 도구 켜기", action: .enableSkillTool)
    }

    static let skillToolNotice = "이 직원은 스킬 기능이 꺼져 있어요."

    // MARK: 쉬운 설명과 설명서

    static let explanationLoading = "쉬운 설명을 만들고 있어요."
    static let byAI = "AI가 쓴 설명"

    static func explanationRetry(_ state: SkillDetailState) -> SkillDetailControl? {
        guard case .unavailable(_, retryable: true) = state.explanation else { return nil }
        return SkillDetailControl(id: "skill.detail.explanation.retry", title: "다시 시도", action: .retryExplanation)
    }

    /// 쉬운 설명이 있으면 설명서는 접어 두고, 없으면(만드는 중·실패·원문) 바로 보인다.
    static func documentCollapsed(_ state: SkillDetailState, expanded: Bool) -> Bool {
        guard case .ready = state.explanation else { return false }
        return !expanded
    }

    static let documentOpenID = "skill.detail.document.open"
    static let documentOpenTitle = "자세한 설명서 보기"
    static let documentLoading = "설명서를 불러오고 있어요."
    static let documentEmpty = "설명서가 비어 있어요."

    static func documentRetry(_ state: SkillDetailState) -> SkillDetailControl? {
        // 공식 스킬로 바뀌어 온 것은 다시 읽어도 같은 답이라 버튼을 두지 않는다.
        guard case .failed(let reason) = state.documentPhase, reason != SkillInstallTarget.sameNameReason else { return nil }
        return SkillDetailControl(id: "skill.detail.document.retry", title: "다시 시도", action: .retryDocument)
    }

    static func originLabel(_ item: SkillItem) -> String {
        if let source = item.sourceLabel, !source.isEmpty { return source }
        switch item.origin {
        case .hub: return "공식 장터"
        case .bundled: return "Hermes 기본 제공"
        case .agent: return "직접 만들었거나 직원이 익힘"
        case .external: return "다른 폴더"
        }
    }

    // MARK: 보안 검사

    struct Scan: Equatable {
        var tone: SkillDetailTone = .plain
        var busy = false
        var title: String
        var detail: String?
        var findings: [HubFinding] = []
        var control: SkillDetailControl?
    }

    static func scan(_ scan: SkillScanState) -> Scan {
        func button(_ title: String) -> SkillDetailControl {
            SkillDetailControl(id: "skill.detail.scan", title: title, action: .scan)
        }
        switch scan {
        case .notScanned:
            return Scan(title: "아직 검사하지 않았어요", detail: "설치할 때도 자동으로 검사해요.", control: button("검사"))
        case .scanning:
            return Scan(busy: true, title: "검사하고 있어요", detail: "길면 1분 넘게 걸려요.")
        case .safe:
            return Scan(tone: .ok, title: "안전", detail: "위험한 내용이 발견되지 않았어요.", control: button("다시 검사"))
        case .caution(let findings):
            return Scan(tone: .caution, title: "주의 \(findings.count)건", detail: "설치할 수 있어요. 아래 내용을 확인해 주세요.",
                        findings: findings, control: button("다시 검사"))
        case .blocked(let reason, let findings):
            return Scan(tone: .bad, title: "설치할 수 없어요", detail: reason, findings: findings, control: button("다시 검사"))
        case .failed(let reason):
            return Scan(tone: .bad, title: "검사하지 못했어요", detail: reason, control: button("다시 검사"))
        }
    }

    static func severity(_ finding: HubFinding) -> String {
        switch finding.severity.lowercased() {
        case "critical": "심각"
        case "high": "높음"
        case "medium": "중간"
        case "low": "낮음"
        default: finding.severity
        }
    }

    static func location(_ finding: HubFinding) -> String {
        finding.line.map { "\(finding.file):\($0)" } ?? finding.file
    }

    // MARK: 켜기·끄기, 계속 보관, 고치기

    struct Switch: Equatable {
        var control: SkillDetailControl
        var isOn: Bool
        var note: String?
    }

    static let lockNote = "켜면 자동 정리에서 빠지고 직원이 내용도 고칠 수 없어요."

    /// 그 직원의 스킬일 때만 있다.
    static func enabledSwitch(_ state: SkillDetailState) -> Switch? {
        guard let enabled = state.item.enabled else { return nil }
        var control = SkillDetailControl(id: "skill.detail.enabled", title: "사용", action: .setEnabled(itemID: state.item.id, !enabled))
        if state.item.toggling {
            control.action = nil
            control.reason = "바꾸고 있어요. 잠시만 기다려 주세요."
            control.busy = true
        }
        return Switch(control: control, isOn: enabled, note: enabled ? "직원이 이 스킬을 써요." : "꺼 두면 직원이 이 스킬을 쓰지 않아요.")
    }

    static func lockSwitch(_ state: SkillDetailState) -> Switch? {
        guard state.item.enabled != nil else { return nil }
        let control = SkillDetailControl(id: "skill.detail.locked", title: "계속 보관",
                                         action: .setLocked(itemID: state.item.id, !state.item.locked))
        return Switch(control: control, isOn: state.item.locked, note: lockNote)
    }

    static func edit(_ state: SkillDetailState) -> SkillDetailControl? {
        guard state.canEdit else { return nil }
        return SkillDetailControl(id: "skill.detail.edit", title: "고치기", action: .openEdit)
    }

    /// 제거할 수 없을 때 버튼 대신 적는 이유.
    static func removeBlocked(_ state: SkillDetailState) -> String? {
        guard !state.canRemove, let reason = state.removeBlockedReason, !reason.isEmpty else { return nil }
        return reason
    }

    static func showsManage(_ state: SkillDetailState) -> Bool {
        enabledSwitch(state) != nil || edit(state) != nil || removeBlocked(state) != nil
    }

    // MARK: 준비물

    static let commandsNote = "프로그램은 따로 설치해야 해요. 스킬을 설치해도 함께 설치되지 않아요."
    static let requirementsLoading = "준비물을 확인하고 있어요."
    static let requirementsNone = "따로 준비할 것이 없어요."
    static let keyAfterSave = "저장한 뒤에는 Hermes에서만 바꿀 수 있어요."
    static let keyAlreadySet = "바꾸려면 Hermes 웹 화면의 Keys에서 하세요."
    static let keyHelpTitle = "키 받는 곳"

    enum Requirements: Equatable {
        case hidden, loading
        case failed(String)
        case empty
        case list
    }

    static func requirements(_ state: SkillDetailState) -> Requirements {
        // 키나 프로그램을 이미 알면 다시 읽는 중이어도 그대로 보인다(쓰던 값을 지키려고).
        if !state.keys.isEmpty || !state.commands.isEmpty { return .list }
        switch state.requirementsPhase {
        case .idle: return .hidden
        case .loading: return .loading
        case .failed(let reason): return .failed(reason)
        case .ready: return .empty
        }
    }

    struct KeyStatus: Equatable {
        var tag: String
        var tone: SkillDetailTone = .plain
        var detail: String?
        var busy = false
    }

    static func keyStatus(_ row: SkillKeyRow) -> KeyStatus {
        let need = row.optional ? "선택" : "필요"
        switch row.state {
        case .checking: return KeyStatus(tag: "확인 중", busy: true)
        case .waitingInstall: return KeyStatus(tag: need, tone: .caution, detail: "스킬을 설치한 뒤에 넣을 수 있어요.")
        case .open: return KeyStatus(tag: need, tone: .caution)
        case .saving: return KeyStatus(tag: "저장 중", busy: true)
        case .failed: return KeyStatus(tag: "저장 실패", tone: .bad)
        case .alreadySet: return KeyStatus(tag: "설정됨", tone: .ok, detail: keyAlreadySet)
        case .blocked(let reason): return KeyStatus(tag: "넣을 수 없음", tone: .bad, detail: reason)
        }
    }

    /// 입력칸에 넘길 오류: 화면이 잡은 것(빔·줄바꿈)이 먼저, 없으면 저장 실패 이유.
    static func keyError(_ row: SkillKeyRow, notice: String?) -> String? {
        if let notice { return notice }
        if case .failed(let reason) = row.state { return reason }
        return nil
    }

    /// 저장 버튼. 막힌 키와 이미 있는 키에는 없다.
    static func keySave(_ row: SkillKeyRow) -> SkillDetailControl? {
        guard row.state.showsField else { return nil }
        let id = "skill.detail.key.save." + row.name
        if row.state == .saving {
            return SkillDetailControl(id: id, title: "저장 중", reason: "저장하고 있어요. 잠시만 기다려 주세요.", busy: true)
        }
        return SkillDetailControl(id: id, title: "저장")
    }

    /// 웹 주소(http·https)만 연다.
    static func keyHelp(_ row: SkillKeyRow) -> URL? {
        guard let url = row.help, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// 스킬·직원·`draftEpoch` 중 하나라도 바뀌면 키 입력칸을 새로 만든다.
    static func draftScope(_ state: SkillDetailState, key: String) -> String {
        [state.item.id, state.staff.profile, String(state.draftEpoch), key].joined(separator: "\u{1F}")
    }
}

/// 키 입력칸 하나가 쓰는 값. 입력칸 화면의 상태에만 있고 다른 곳에 저장하지 않는다.
struct SkillKeyDraft: Equatable {
    private(set) var text = ""
    /// 보내지 않은 이유(빔·가운데 줄바꿈).
    private(set) var notice: String?

    static let emptyNotice = "키를 넣어 주세요."
    static let newlineNotice = "키 가운데에 줄바꿈이 있어요. 한 줄로 넣어 주세요."

    static func draftID(_ name: String) -> String { "key:" + name }

    /// 저장될 글자 수(앞뒤 공백·줄바꿈은 뺀다).
    var count: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).count }

    /// 값이 생기거나 비었을 때만 알릴 일을 돌려준다. 내용은 넘기지 않는다.
    mutating func edit(_ new: String, name: String) -> SkillMarketAction? {
        guard new != text else { return nil }
        let wasEmpty = text.isEmpty
        text = new
        notice = nil
        return wasEmpty == new.isEmpty ? nil : .draftChanged(id: Self.draftID(name), dirty: !new.isEmpty)
    }

    /// 저장 누름. 저장 중이거나 넣을 수 없는 줄이면 보내지 않는다.
    mutating func save(_ row: SkillKeyRow) -> SkillMarketAction? {
        guard row.state.showsField, row.state != .saving else { return nil }
        switch SkillSecretText.normalized(text) {
        case .value(let value):
            notice = nil
            return .saveKey(name: row.name, value: value)
        case .empty:
            notice = Self.emptyNotice
            return nil
        case .containsNewline:
            notice = Self.newlineNotice
            return nil
        }
    }

    /// 입력칸이 사라질 때: 쓰던 값이 있었으면 없어졌다고 알린다.
    func discarded(name: String) -> SkillMarketAction? {
        text.isEmpty ? nil : .draftChanged(id: Self.draftID(name), dirty: false)
    }
}
