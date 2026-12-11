// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetSettingsWindow.swift의 펫 이름·크기·말풍선·세 손가락 탭·미리보기 부분).
// 변경: 원본의 계정·Discord·권한·갱신 탭은 가져오지 않았다. 값은 `PetSettings`(UserDefaults)에만 쓴다.
// 이름 1~20자 검사, 크기 25~200%, 말풍선 항상 보이기·바로 답하기, 세 손가락 탭(쓸 수 없으면 꺼짐 표시)이 원본과 같다.
import AppKit

@MainActor
final class PetSettingsWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    let nameField = NSTextField(string: "")
    let nameHint = NSTextField(labelWithString: "1~20자 · 엔터로 저장해요.")
    let scaleSlider = NSSlider(value: 100, minValue: PetSettings.scaleRange.lowerBound, maxValue: PetSettings.scaleRange.upperBound, target: nil, action: nil)
    let scaleValue = NSTextField(labelWithString: "100%")
    let bubbleCheck = NSButton(checkboxWithTitle: "말풍선 항상 보이기", target: nil, action: nil)
    let bubbleReplyCheck = NSButton(checkboxWithTitle: "말풍선에서 바로 답하기", target: nil, action: nil)
    let threeTapCheck = NSButton(checkboxWithTitle: ThreeTapController.title, target: nil, action: nil)
    let threeTapHint = NSTextField(wrappingLabelWithString: "")
    let previewButton = NSButton(title: "동작 미리보기", target: nil, action: nil)
    let pointerButton = NSButton(title: "마우스 따라보기 미리보기", target: nil, action: nil)
    let resetButton = NSButton(title: "펫 위치 초기화", target: nil, action: nil)
    private let settings: PetSettings
    private let threeTap: ThreeTapController
    /// 이름·크기처럼 창이 직접 저장한 값을 화면에 맞춘다.
    var onChange: (() -> Void)?
    /// 체크 3개·미리보기 2개·위치 초기화(P4)는 이름 있는 동작으로 넘긴다. 저장과 반영은 `PetActionRunner`가 한다.
    var onAction: ((PetAction) -> Void)?

    init(settings: PetSettings, threeTap: ThreeTapController) {
        self.settings = settings; self.threeTap = threeTap
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 380), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = "펫 설정"
        window.isReleasedWhenClosed = false
        window.delegate = self
        // 펫(.floating)과 전체화면 위에서도 보이게 한 단계 위에 둔다.
        window.level = NSWindow.Level(rawValue: PetWindowPolicy.baseLevel.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        build()
        threeTap.onChange = { [weak self] in self?.updateThreeTap() }
        refresh()
    }

    func show() {
        refresh()
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 저장된 값을 컨트롤에 다시 채운다.
    func refresh() {
        nameField.stringValue = settings.name
        scaleSlider.doubleValue = settings.scalePercent
        scaleValue.stringValue = "\(Int(settings.scalePercent.rounded()))%"
        bubbleCheck.state = settings.bubbleAlwaysShown ? .on : .off
        bubbleReplyCheck.state = settings.bubbleReplyEnabled ? .on : .off
        updateThreeTap()
    }

    /// 세 손가락 탭 줄. 이 Mac에서 쓸 수 없으면 꺼 두고 이유만 작게 보여 준다(알림 없음).
    func updateThreeTap() {
        threeTapCheck.state = threeTap.enabled && !threeTap.unavailable ? .on : .off
        threeTapCheck.isEnabled = !threeTap.unavailable
        threeTapHint.stringValue = threeTap.statusText
    }

    private func build() {
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content
        func label(_ text: String, y: CGFloat) -> NSTextField {
            let field = NSTextField(labelWithString: text); field.frame = CGRect(x: 20, y: y, width: 90, height: 20); content.addSubview(field); return field
        }
        _ = label("펫 이름", y: 336)
        nameField.frame = CGRect(x: 116, y: 332, width: 300, height: 24); nameField.delegate = self; content.addSubview(nameField)
        nameHint.font = .systemFont(ofSize: 11); nameHint.textColor = .secondaryLabelColor
        nameHint.frame = CGRect(x: 116, y: 310, width: 300, height: 16); content.addSubview(nameHint)
        _ = label("펫 크기", y: 272)
        scaleSlider.frame = CGRect(x: 116, y: 270, width: 240, height: 24); scaleSlider.target = self; scaleSlider.action = #selector(scaleChanged)
        content.addSubview(scaleSlider)
        scaleValue.frame = CGRect(x: 364, y: 272, width: 52, height: 20); content.addSubview(scaleValue)
        for (index, check) in [bubbleCheck, bubbleReplyCheck, threeTapCheck].enumerated() {
            check.frame = CGRect(x: 20, y: 232 - CGFloat(index) * 28, width: 400, height: 20)
            check.target = self; content.addSubview(check)
        }
        bubbleCheck.action = #selector(bubbleChanged)
        bubbleReplyCheck.action = #selector(bubbleReplyChanged)
        threeTapCheck.action = #selector(threeTapChanged)
        threeTapHint.font = .systemFont(ofSize: 11); threeTapHint.textColor = .secondaryLabelColor
        threeTapHint.frame = CGRect(x: 40, y: 138, width: 380, height: 32); content.addSubview(threeTapHint)
        for (index, button) in [previewButton, pointerButton, resetButton].enumerated() {
            button.frame = CGRect(x: 20, y: 96 - CGFloat(index) * 34, width: 200, height: 28)
            button.bezelStyle = .rounded; button.target = self; content.addSubview(button)
        }
        previewButton.action = #selector(previewTapped)
        pointerButton.action = #selector(pointerTapped)
        resetButton.action = #selector(resetTapped)
    }

    // MARK: 동작

    @objc private func scaleChanged() {
        settings.scalePercent = scaleSlider.doubleValue
        scaleValue.stringValue = "\(Int(settings.scalePercent.rounded()))%"
        onChange?()
    }
    @objc private func bubbleChanged() { onAction?(.setBubbleAlwaysShown(bubbleCheck.state == .on)) }
    @objc private func bubbleReplyChanged() { onAction?(.setBubbleReplyEnabled(bubbleReplyCheck.state == .on)) }
    @objc private func threeTapChanged() { onAction?(.setThreeTapEnabled(threeTapCheck.state == .on)); updateThreeTap() }
    @objc private func previewTapped() { onAction?(.previewMotion) }
    @objc private func pointerTapped() { onAction?(.previewPointer) }
    @objc private func resetTapped() { onAction?(.resetPosition) }

    /// 엔터로 이름을 저장한다. 규칙에 어긋나면 저장하지 않고 이유를 보여 준다.
    func controlTextDidEndEditing(_ notification: Notification) { commitName() }
    func commitName() {
        if let message = PetIdentity.validationMessage(for: nameField.stringValue) {
            nameHint.stringValue = message; nameHint.textColor = .systemRed
            return
        }
        settings.name = nameField.stringValue
        nameField.stringValue = settings.name
        nameHint.stringValue = "1~20자 · 엔터로 저장해요."; nameHint.textColor = .secondaryLabelColor
        onChange?()
    }
}
