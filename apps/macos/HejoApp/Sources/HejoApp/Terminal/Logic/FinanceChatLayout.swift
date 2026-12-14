import CoreGraphics

enum FinanceChatLayout {
    static let defaultWidth: CGFloat = 354
    static let sidebarWidth: CGFloat = 174
    private static let minimumWidth: CGFloat = 294
    private static let contentMinimum: CGFloat = 560

    static func range(windowWidth: CGFloat) -> ClosedRange<CGFloat> {
        let reserved = sidebarWidth + 1 + contentMinimum + TerminalColumnLayout.connectorWidth
        return minimumWidth...max(minimumWidth, windowWidth - reserved)
    }

    /// 창이 좁아져도 저장한 너비는 유지하고 표시할 때만 제한한다.
    static func clamped(_ width: CGFloat, windowWidth: CGFloat) -> CGFloat {
        let limits = range(windowWidth: windowWidth)
        return min(max(width.isFinite ? width : defaultWidth, limits.lowerBound), limits.upperBound)
    }
}
