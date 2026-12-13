import AppKit
import SwiftUI

struct TerminalNavigationRail: View {
    enum Item: String {
        case chat, finance, settings

        var label: String {
            switch self {
            case .chat: "채팅"
            case .finance: "가계부"
            case .settings: "설정"
            }
        }

        var symbol: String {
            switch self {
            case .chat: "bubble.left.and.bubble.right"
            case .finance: "creditcard"
            case .settings: "gearshape"
            }
        }
    }

    let selection: Item
    let select: (Item) -> Void

    var body: some View {
        VStack(spacing: 8) {
            button(.chat)
            button(.finance)
            Spacer(minLength: 8)
            button(.settings)
        }
        .frame(width: TerminalColumnLayout.leftInset)
    }

    private func button(_ item: Item) -> some View {
        RailButton(item: item, selected: selection == item) { select(item) }
            .frame(width: 32, height: 32)
    }
}

private struct RailButton: NSViewRepresentable {
    let item: TerminalNavigationRail.Item
    let selected: Bool
    let activate: () -> Void
    @Environment(\.palette) private var palette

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
