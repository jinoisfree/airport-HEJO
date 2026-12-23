import AppKit
import SwiftUI

struct TerminalNavigationRail: View {
    enum Item: String {
        case chat, finance, skills, settings

        var label: String {
            switch self {
            case .chat: "채팅"
            case .finance: "가계부"
            case .skills: "스킬 장터"
            case .settings: "설정"
            }
        }

        var symbol: String {
            switch self {
            case .chat: "bubble.left.and.bubble.right"
            case .finance: "creditcard"
            case .skills: "storefront"
            case .settings: "gearshape"
            }
        }
    }

    let selection: Item
    let select: (Item) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 8) {
            button(.chat)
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

    private func button(_ item: Item) -> some View {
        RailButton(item: item, selected: selection == item) { select(item) }
    }
}

private struct RailButton: NSViewRepresentable {
    let item: TerminalNavigationRail.Item
    let selected: Bool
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
