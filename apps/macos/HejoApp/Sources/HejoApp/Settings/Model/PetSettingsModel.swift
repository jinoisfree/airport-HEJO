// HEJO v1 7단계 신규(갈래 S). 펫 탭(S17). 기존 `PetSettings`의 항목(이름·크기·말풍선·바로 답하기·세 손가락 탭·미리보기·위치 초기화)을
// 같은 UserDefaults 키로 읽고 쓴다. `onAction`이 있으면 기존 `PetActionRunner`로 보내 저장·반영을 거기서 하게 한다(옛 창과 같은 경로).
import Foundation

@MainActor
final class PetSettingsModel: ObservableObject {
    static let nameHintDefault = "1~20자 · 엔터로 저장해요."

    let settings: PetSettings
    /// 이름 있는 펫 동작을 받는 곳(`PetActionRunner.dispatch`). 없으면 설정을 직접 쓴다.
    var onAction: ((PetAction) -> Void)?
    /// 이름·크기처럼 이 모델이 직접 저장한 값을 펫 화면에 맞춘다.
    var onChange: (() -> Void)?
    /// 세 손가락 탭을 이 Mac에서 쓸 수 있는지와 안내 글.
    var threeTapStatus: () -> (unavailable: Bool, text: String)

    @Published private(set) var nameHint = PetSettingsModel.nameHintDefault
    @Published private(set) var nameIsInvalid = false

    init(
        settings: PetSettings, onAction: ((PetAction) -> Void)? = nil, onChange: (() -> Void)? = nil,
        threeTapStatus: @escaping () -> (unavailable: Bool, text: String) = { (false, "") }
    ) {
        self.settings = settings
        self.onAction = onAction
        self.onChange = onChange
        self.threeTapStatus = threeTapStatus
    }

    var name: String { settings.name }
    var scalePercent: Double { settings.scalePercent }
    var bubbleAlwaysShown: Bool { settings.bubbleAlwaysShown }
    var bubbleReplyEnabled: Bool { settings.bubbleReplyEnabled }
    var threeTapEnabled: Bool {
        let status = threeTapStatus()
        return settings.threeTapEnabled && !status.unavailable
    }

    /// 엔터로 이름 저장. 규칙(1~20자 등)에 어긋나면 저장하지 않고 이유를 보인다.
    @discardableResult
    func commitName(_ input: String) -> Bool {
        if let message = PetIdentity.validationMessage(for: input) {
            nameHint = message; nameIsInvalid = true
            return false
        }
        settings.name = input
        nameHint = Self.nameHintDefault; nameIsInvalid = false
        objectWillChange.send()
        onChange?()
        return true
    }

    func setScale(_ percent: Double) {
        settings.scalePercent = percent
        objectWillChange.send()
        onChange?()
    }

    func setBubbleAlwaysShown(_ on: Bool) { route(.setBubbleAlwaysShown(on)) { $0.bubbleAlwaysShown = on } }
    func setBubbleReplyEnabled(_ on: Bool) { route(.setBubbleReplyEnabled(on)) { $0.bubbleReplyEnabled = on } }
    func setThreeTapEnabled(_ on: Bool) { route(.setThreeTapEnabled(on)) { $0.threeTapEnabled = on } }
    func previewMotion() { onAction?(.previewMotion) }
    func previewPointer() { onAction?(.previewPointer) }
    func resetPosition() { route(.resetPosition) { $0.position = nil } }

    private func route(_ action: PetAction, direct: (PetSettings) -> Void) {
        if let onAction { onAction(action) } else { direct(settings) }
        objectWillChange.send()
    }
}
