// 실제 SwiftUI 뷰를 `NSHostingView`에 올려 크기를 재는 시험 도구(창·트랙패드·키체인 없이 메모리에서만 그린다).
// 접근성 트리는 창 없는 호스팅 뷰에서는 만들어지지 않아(SwiftUI가 AX 클라이언트가 붙을 때만 만든다) 읽지 않는다.
// 이름표는 뷰가 쓰는 상수(`BoardingPassHeader.copyTitle` 등)와 소스 검사로, 실제 AXPress는 scripts/ui-smoke가 확인한다.
import AppKit
import SwiftUI

@testable import HejoApp

@MainActor
enum ViewProbe {
    /// 뷰를 고정 폭에 놓고 레이아웃한 호스팅 뷰. 높이는 뷰가 스스로 정한다.
    static func host<V: View>(_ view: V, width: CGFloat, dark: Bool = true) -> NSHostingView<AnyView> {
        let root = AnyView(
            view.frame(width: width)
                .environment(\.palette, TerminalPalette.make(isDark: dark))
                .environment(\.hejoReduceMotion, true))
        let hosting = NSHostingView(rootView: root)
        let size = hosting.fittingSize
        hosting.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    /// 고정 폭에서 뷰가 스스로 정하는 높이(`fittingSize.height`).
    static func fittingHeight<V: View>(of view: V, width: CGFloat, dark: Bool = true) -> CGFloat {
        host(view, width: width, dark: dark).fittingSize.height
    }
}

/// 앱 소스 파일 글(이름표가 남아 있는지 보는 검사용).
enum SourceFiles {
    static func terminalView(_ name: String) throws -> String {
        let url = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}

// MARK: 10단계 추가 3: 너비 측정

/// `ReportLayout`이 본 자식의 크기를 담는 상자.
final class SizeSink: @unchecked Sendable {
    var size: CGSize = .zero
}

/// 자식에게 제안한 폭(`proposal.width`)에서 자식이 스스로 정한 크기를 `sink`에 적는다. 자식이 제안보다 넓게 답하면
/// 그 폭에서 줄일 수 없는(고정 너비 칸·최소 너비 틀이 넘치는) 내용이라는 뜻이다.
struct ReportLayout: Layout {
    let sink: SizeSink

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(proposal)
        if proposal.width != nil { sink.size = size }
        return CGSize(width: proposal.width ?? size.width, height: proposal.height ?? size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension ViewProbe {
    /// 뷰의 '자연 너비': 가로로 제한받지 않을 때 내용이 차지하는 너비(글자는 한 줄로 펼쳐진다).
    static func naturalWidth<V: View>(of view: V, dark: Bool = true) -> CGFloat {
        let root = AnyView(
            view.fixedSize()
                .environment(\.palette, TerminalPalette.make(isDark: dark))
                .environment(\.hejoReduceMotion, true))
        return NSHostingView(rootView: root).fittingSize.width
    }

    /// `width`×`height` 칸을 제안했을 때 뷰가 스스로 정한 크기. 너비가 `width`보다 크면 그 칸에 들어가지 못하고 넘친다.
    static func reportedSize<V: View>(of view: V, proposedWidth width: CGFloat, height: CGFloat = 600, dark: Bool = true) -> CGSize {
        let sink = SizeSink()
        let root = AnyView(
            ReportLayout(sink: sink) { view }
                .frame(width: width, height: height)
                .environment(\.palette, TerminalPalette.make(isDark: dark))
                .environment(\.hejoReduceMotion, true))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.layoutSubtreeIfNeeded()
        return sink.size
    }
}
