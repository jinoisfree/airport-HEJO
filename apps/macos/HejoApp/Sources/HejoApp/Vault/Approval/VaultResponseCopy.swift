import AppKit

@MainActor
final class VaultResponseCopy {
    private let pasteboard: NSPasteboard
    private var ownedChangeCount: Int?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    func copy(_ response: String) -> Bool {
        let item = NSPasteboardItem()
        guard !response.isEmpty,
              item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setString(response, forType: .string) else { return false }

        // 쓰기 직후 다른 앱이 복사한 항목을 우리 것으로 기록하지 않는다.
        ownedChangeCount = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([item]), pasteboard.changeCount == ownedChangeCount else {
            clear()
            return false
        }
        return true
    }

    func clear() {
        guard let count = ownedChangeCount else { return }
        ownedChangeCount = nil
        if pasteboard.changeCount == count {
            pasteboard.clearContents()
        }
    }
}
