import SwiftUI

@MainActor
final class DeviceActivityPanel {
    private weak var pet: NSPanel?
    private let openChat: () -> Void
    private let panel = NSPanel(contentRect: CGRect(origin: .zero, size: DeviceActivity.size),
                                styleMask: PetWindowPolicy.styleMask, backing: .buffered, defer: true)
    private var observers: [NSObjectProtocol] = []

    init(pet: NSPanel, openChat: @escaping () -> Void) {
        self.pet = pet
        self.openChat = openChat
        panel.contentView = nil
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = PetWindowPolicy.collectionBehavior
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: pet, queue: .main) { [weak self] _ in
                // PetController가 패널 프레임을 바꾼 다음 새 배치를 적용한다.
                Task { @MainActor in self?.place() }
            })
        }
        refresh()
    }

    private func refresh() {
        guard pet != nil else { return }
        let state = withObservationTracking {
            DeviceActivityModel.shared.state
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        if state == .idle {
            panel.orderOut(nil)
            panel.contentView = nil
        } else if panel.contentView == nil {
            panel.contentView = NSHostingView(rootView: DeviceActivityBadge(openChat: openChat))
            place()
            panel.orderFrontRegardless()
        }
    }

    private func place() {
        guard panel.contentView != nil, let pet, let placement = (pet.contentView as? PetView)?.placement,
              let screen = pet.screen else { return }
        panel.level = pet.level
        panel.setFrame(DeviceActivity.frame(for: placement, screen: screen.visibleFrame), display: true)
    }

    func tearDown() {
        pet = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        panel.close()
        panel.contentView = nil
    }
}
