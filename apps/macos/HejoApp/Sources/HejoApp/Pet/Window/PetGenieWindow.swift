// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: PetController.swift의 genie 갱신·PetView.updateGenie).
// 변경: 변형 그림을 펫 창 안이 아니라 터미널 창 전체와 펫을 덮는 투명한 별도 패널에 그린다(터미널은 별도 창이므로).
import AppKit

/// 터미널 창 그림이 펫으로 빨려 들어가거나 펫에서 펼쳐지는 동안만 뜨는 투명 패널. 마우스를 통과시킨다.
@MainActor
final class PetGenieWindow: PetGenieStage {
    let panel: NSPanel
    let view = GenieView()
    /// 변형이 향하는 펫 머리의 화면 좌표.
    var petTarget: () -> CGPoint = { .zero }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: PetWindowPolicy.styleMask, backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = PetWindowPolicy.genieLevel
        panel.collectionBehavior = PetWindowPolicy.collectionBehavior
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        view.wantsLayer = true
        panel.contentView = view
    }

    func begin(image: NSImage, terminalFrame: CGRect) {
        let target = petTarget()
        let frame = terminalFrame.union(CGRect(x: target.x - 1, y: target.y - 1, width: 2, height: 2)).insetBy(dx: -8, dy: -8).integral
        panel.setFrame(frame, display: false)
        view.frame = CGRect(origin: .zero, size: frame.size)
        view.unload()
        view.rect = terminalFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        view.target = CGPoint(x: target.x - frame.minX, y: target.y - frame.minY)
        // 터미널이 펫보다 아래에 있으면 입구가 위쪽 가장자리에 생긴다.
        view.below = view.target.y >= view.rect.midY
        view.progress = 1
        view.load(image)
        panel.orderFrontRegardless()
    }

    func render(progress: CGFloat) {
        view.progress = progress
        view.updateStrips()
    }

    func end() {
        view.unload()
        panel.orderOut(nil)
    }
}
