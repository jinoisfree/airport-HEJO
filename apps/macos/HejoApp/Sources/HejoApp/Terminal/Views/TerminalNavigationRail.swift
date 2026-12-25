import AppKit
import SwiftUI

struct TerminalNavigationRail: View {
    enum Item: String {
        case chat, artifacts, schedule, finance, skills, settings

        var label: String {
            switch self {
            case .chat: "채팅"
            case .artifacts: "아티팩트"
            case .schedule: "예약"
            case .finance: "가계부"
            case .skills: "스킬 장터"
            case .settings: "설정"
            }
        }

        var symbol: String {
            switch self {
            case .chat: "bubble.left.and.bubble.right"
            case .artifacts: "suitcase"
            case .schedule: "clock"
            case .finance: "creditcard"
            case .skills: "storefront"
            case .settings: "gearshape"
            }
        }

        /// 배지 숫자를 VoiceOver로 읽는 말.
        func badgeText(_ count: Int) -> String {
            self == .schedule ? "확인이 필요한 예약 \(count)개" : "새 결과물 \(count)개"
        }
    }

    let selection: Item
    /// 아직 안 열어 본 결과물 수. 0이면 배지가 없다.
    var unreadArtifacts = 0
    /// 확인이 필요한 예약 수.
    var scheduleAttention = 0
    let select: (Item) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 8) {
            button(.chat)
            button(.artifacts, badge: unreadArtifacts)
            button(.schedule, badge: scheduleAttention)
            button(.finance)
            button(.skills)
            Spacer(minLength: 8)
            button(.settings)
        }
        .padding(.horizontal, TerminalColumnLayout.railPadding)
        .overlay(alignment: .trailing) {
            palette.line.frame(width: 1 / displayScale)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.trailing, TerminalColumnLayout.railGap)
    }

    private func button(_ item: Item, badge: Int = 0) -> some View {
        RailButton(item: item, selected: selection == item, badge: badge) { select(item) }
            .overlay(alignment: .topTrailing) {
                if badge > 0 {
                    Text(badge > 99 ? "99+" : "\(badge)")
                        .font(.mono(10, .bold))
                        .foregroundStyle(Color(hex: 0x071525))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(TerminalPalette.boardBlue, in: Capsule())
                        .overlay(Capsule().inset(by: -1).stroke(palette.background, lineWidth: 2))
                        .offset(x: 4, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct RailButton: NSViewRepresentable {
    let item: TerminalNavigationRail.Item
    let selected: Bool
    let badge: Int
    let activate: () -> Void
    @Environment(\.palette) private var palette

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NavigationButton, context: Context) -> CGSize? {
        let side = TerminalColumnLayout.railButtonSize
        return CGSize(width: side, height: side)
    }

    func makeNSView(context: Context) -> NavigationButton {
        let button = NavigationButton()
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.wantsLayer = true
        button.layer?.cornerRadius = 9
        button.target = button
        button.action = #selector(NavigationButton.choose)
        button.toolTip = item.label
        button.setAccessibilityLabel(item.label)
        button.setAccessibilityIdentifier("nav." + item.rawValue)
        return button
    }

    func updateNSView(_ button: NavigationButton, context: Context) {
        button.activate = activate
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilitySelected(selected)
        button.setAccessibilityValue(badge > 0 ? item.badgeText(badge) : nil)
        button.image = NSImage(systemSymbolName: item.symbol + (selected ? ".fill" : ""), accessibilityDescription: item.label)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        button.contentTintColor = NSColor(selected ? TerminalPalette.amberInk : palette.ink)
        button.layer?.backgroundColor = selected ? NSColor(palette.accent).cgColor : nil
    }
}

final class NavigationButton: NSButton {
    var activate: (() -> Void)?

    // 기본 버튼은 심볼마다 정렬 영역 밖에 여백을 더한다. 선택 배경과 레이아웃을 일치시킨다.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    @objc func choose() {
        if isEnabled { activate?() }
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           event.charactersIgnoringModifiers == " " || event.charactersIgnoringModifiers == "\r" {
            if !event.isARepeat { choose() }
        } else {
            super.keyDown(with: event)
        }
    }
}
