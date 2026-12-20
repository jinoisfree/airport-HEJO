import AppKit
import SwiftUI

/// 금고 시트의 최대 높이. 시트는 창 내용 위쪽에서 아래로 내려오므로, 그 위치부터 화면의 보이는 영역(Dock·메뉴 막대 제외) 아래 끝까지만 쓴다.
enum VaultSheetMetrics {
    static let margin: CGFloat = 16
    static let minimumHeight: CGFloat = 260
    static let fallbackHeight: CGFloat = 600

    /// `visible`은 화면의 보이는 영역, `sheetTop`은 시트가 매달리는 창 내용의 위 끝(AppKit 좌표, 위가 큰 y).
    static func maxHeight(visible: CGRect, sheetTop: CGFloat?) -> CGFloat {
        let top = min(sheetTop ?? visible.maxY, visible.maxY)
        return max(minimumHeight, top - visible.minY - margin)
    }

    @MainActor static func current() -> CGFloat {
        let app = NSApplication.shared
        guard let window = app.mainWindow ?? app.keyWindow,
              let screen = window.screen ?? NSScreen.main else {
            return NSScreen.main.map { maxHeight(visible: $0.visibleFrame, sheetTop: nil) } ?? fallbackHeight
        }
        let top = window.frame.minY + window.contentLayoutRect.maxY
        return maxHeight(visible: screen.visibleFrame, sheetTop: top)
    }
}

private struct VaultSheetContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 내용이 길면 스크롤되고 아래 버튼 줄은 항상 보이는 시트 틀.
struct VaultSheetScaffold<Content: View, Footer: View>: View {
    let width: CGFloat
    var maxHeight: CGFloat?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer
    @Local private var contentHeight: CGFloat = 0
    /// 아래 버튼 줄과 구분선이 차지하는 높이(대략). 스크롤 영역의 상한에서 뺀다.
    static var footerReserve: CGFloat { 64 }

    var body: some View {
        let limit = max(120, (maxHeight ?? VaultSheetMetrics.current()) - Self.footerReserve)
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                content
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: VaultSheetContentHeight.self, value: proxy.size.height)
                    })
            }
            .frame(height: contentHeight > 0 ? min(contentHeight, limit) : nil)
            .frame(maxHeight: limit)
            .onPreferenceChange(VaultSheetContentHeight.self) { contentHeight = $0 }
            Divider()
            footer
                .padding(.horizontal, 24).padding(.vertical, 14)
                .accessibilityIdentifier("vault.sheet.footer")
        }
        .frame(width: width)
    }
}
