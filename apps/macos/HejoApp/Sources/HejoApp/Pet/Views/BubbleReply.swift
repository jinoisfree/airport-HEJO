// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: BubbleReply.swift의 BubbleReply·BubbleReplyHover·BubbleReplyCard).
// 변경: 대화 컨트롤러·초안 저장·여러 줄 편집기 대신 한 줄 입력과 주입한 전송 동작을 쓴다. 0.3초 머무름·0.6초 접힘 규칙은 원본과 같다.
// 보내기 단추가 공용 버튼 반응(올림·누름, `HejoFeedbackButton`)을 낸다. 비활성 때 불투명도 0.4는 그대로다.
import AppKit

struct BubbleReplyTarget: Equatable {
    var topicID: String
    var profile: String?
    var speaker: String
}

enum BubbleReply {
    static let dwell: TimeInterval = 0.3, foldDelay: TimeInterval = 0.6
    static let accessibilityName = "말풍선 답하기", sendName = "보내기"
    static func placeholder(_ target: BubbleReplyTarget) -> String {
        (target.speaker.isEmpty ? "직원" : target.speaker) + "에게 답하기…"
    }
    /// `terminalOpen`은 사용자가 창을 보고 있다는 뜻이다. 가려졌거나 최소화돼 있으면 말풍선에서 답할 수 있다.
    struct Surroundings {
        var enabled = true, connected = true, paused = false, resting = false, terminalOpen = false, bubbleShown = true, hasTarget = true
    }
    static func canOpen(_ s: Surroundings) -> Bool {
        s.enabled && s.connected && !s.paused && !s.resting && !s.terminalOpen && s.bubbleShown && s.hasTarget
    }
}

/// 말풍선 위에 포인터가 0.3초 머물면 입력줄이 나오고, 벗어나 0.6초 지나면 접힌다.
struct BubbleReplyHover {
    private(set) var open = false
    private var entered: TimeInterval?
    private var left: TimeInterval?
    private var foldAt: TimeInterval?
    /// 접은 뒤에는 포인터가 한 번 나갔다 와야 입력줄이 다시 나온다.
    private var armed = true

    /// `holds`는 입력줄에 초안이 있거나 입력 중이라는 뜻.
    mutating func update(now: TimeInterval, eligible: Bool, pointerOver: Bool, holds: Bool) {
        if !pointerOver { armed = true }
        guard eligible else { open = false; entered = nil; left = nil; foldAt = nil; return }
        if open {
            if let at = foldAt, now >= at, !holds { open = false; foldAt = nil; left = nil; armed = false; return }
            if pointerOver || holds { left = nil; return }
            if left == nil { left = now }
            if now - left! >= BubbleReply.foldDelay { open = false; left = nil; foldAt = nil }
        } else {
            guard pointerOver, armed else { entered = nil; return }
            if entered == nil { entered = now }
            if now - entered! >= BubbleReply.dwell { open = true; entered = nil; left = nil; foldAt = nil }
        }
    }
    /// 일부러 여는 경우(VoiceOver 등).
    mutating func forceOpen() { open = true; entered = nil; left = nil; foldAt = nil; armed = true }
    /// Esc: 바로 접는다.
    mutating func fold() { open = false; entered = nil; left = nil; foldAt = nil; armed = false }
    /// 보낸 뒤: 지연이 지나면 접는다.
    mutating func foldSoon(now: TimeInterval) { foldAt = now + BubbleReply.foldDelay }
}

/// 말풍선에서 바로 답하는 한 줄 입력. 보내기는 주입한 `onSubmit`이 한다.
@MainActor
final class BubbleReplyCard: NSView, NSTextFieldDelegate {
    let capsule = NSView(), field = NSTextField(string: ""), send = HejoFeedbackButton(), problemLabel = NSTextField(labelWithString: "")
    private(set) var target: BubbleReplyTarget?
    private(set) var hover = BubbleReplyHover()
    private(set) var eligible = false
    private var problem = "", submitting = false
    private var targetGeneration = 0
    var onGeometry: (() -> Void)?
    /// 보낸다. 성공하면 `true`, 실패하면 이유 문구를 `problem`으로 보여 준다.
    var onSubmit: ((String, BubbleReplyTarget) async -> Bool)?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var focused: Bool { window?.firstResponder === field.currentEditor() && field.currentEditor() != nil }
    var visible: Bool { hover.open && target != nil }
    private var holdsOpen: Bool { !field.stringValue.isEmpty || focused || submitting }
    /// 접어 둔 초안은 보존하되 말풍선의 남은 표시 시간은 계속 흐른다.
    var isInteracting: Bool { visible && !isHiddenOrHasHiddenAncestor && holdsOpen }
    var height: CGFloat { 46 + (problem.isEmpty ? 0 : 18) }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        capsule.wantsLayer = true
        capsule.layer?.cornerRadius = 16
        capsule.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
        capsule.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        capsule.layer?.borderWidth = 1
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: 13); field.delegate = self; field.cell?.isScrollable = true
        field.setAccessibilityLabel(BubbleReply.accessibilityName)
        problemLabel.font = .systemFont(ofSize: 11); problemLabel.textColor = .systemRed; problemLabel.lineBreakMode = .byTruncatingTail
        send.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: BubbleReply.sendName)
        send.isBordered = false; send.contentTintColor = .white; send.wantsLayer = true
        send.layer?.cornerRadius = 14; send.layer?.backgroundColor = NSColor.systemBlue.cgColor
        send.feedbackCornerRadius = 14; send.disabledAlpha = 0.4
        send.setAccessibilityLabel(BubbleReply.sendName); send.target = self; send.action = #selector(submit)
        addSubview(capsule); addSubview(field); addSubview(send); addSubview(problemLabel)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func aim(_ next: BubbleReplyTarget?) {
        let wasVisible = visible
        if target?.topicID != next?.topicID || target?.profile != next?.profile {
            targetGeneration += 1
            releaseFocus()
            field.stringValue = ""
            setProblem("")
        }
        target = next
        field.placeholderString = next.map(BubbleReply.placeholder)
        isHidden = !visible
        if wasVisible != visible { onGeometry?() }
        updateControls()
    }
    func update(_ surroundings: BubbleReply.Surroundings, pointerOver: Bool) {
        eligible = BubbleReply.canOpen(surroundings)
        let was = visible
        hover.update(now: now(), eligible: eligible, pointerOver: pointerOver, holds: holdsOpen)
        if !visible { releaseFocus() }
        isHidden = !visible
        if was != visible { onGeometry?() }
        updateControls()
    }
    func openNow() { guard eligible else { return }; hover.forceOpen(); isHidden = false; onGeometry?() }
    @discardableResult func escape() -> Bool {
        guard visible else { return false }
        hover.fold(); releaseFocus(); isHidden = true; onGeometry?(); return true
    }
    private func releaseFocus() { if focused { window?.makeFirstResponder(nil); window?.resignKey() } }
    private func updateControls() {
        send.isEnabled = target != nil && !submitting && !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        needsLayout = true
    }
    func controlTextDidChange(_ obj: Notification) { updateControls() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { submit(); return true }
        return false
    }
    @objc func submit() {
        let draft = field.stringValue
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard eligible, !submitting, let target, !text.isEmpty, let onSubmit else { return }
        let generation = targetGeneration
        submitting = true; releaseFocus(); updateControls()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.submitting = false; self.onGeometry?(); self.updateControls() }
            guard self.targetGeneration == generation else { return }
            let accepted = await onSubmit(text, target)
            guard self.targetGeneration == generation, self.field.stringValue == draft else { return }
            if accepted { self.field.stringValue = ""; self.setProblem(""); self.hover.foldSoon(now: self.now()) }
            else { self.setProblem("보내지 못했어요"); self.hover.forceOpen() }
        }
    }
    private func setProblem(_ text: String) { problem = text; problemLabel.stringValue = text }
    override func layout() {
        super.layout()
        let line: CGFloat = problem.isEmpty ? 0 : 18
        problemLabel.isHidden = problem.isEmpty; problemLabel.frame = CGRect(x: 14, y: 5, width: max(0, bounds.width - 28), height: 18)
        capsule.frame = CGRect(x: 10, y: 7 + line, width: max(1, bounds.width - 54), height: 32)
        field.frame = CGRect(x: 22, y: 14 + line, width: max(1, bounds.width - 78), height: 18)
        send.frame = CGRect(x: max(10, bounds.width - 38), y: 9 + line, width: 28, height: 28)
    }
}
