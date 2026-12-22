import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite("아티팩트 판 비교 화면", .serialized, .oneWindow)
@MainActor
struct ArtifactDiffViewTests {
    @MainActor
    private final class Host {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>

        init(_ view: ArtifactDiffView, width: CGFloat = 860) {
            if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
            hosting = NSHostingView(rootView: Self.wrap(view))
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 640), styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = UUID().uuidString
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            keepTestLoopRunning()
            window.makeKeyAndOrderFront(nil)
        }

        static func wrap(_ view: ArtifactDiffView) -> AnyView {
            AnyView(view.environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true))
        }

        func show(_ view: ArtifactDiffView) { hosting.rootView = Self.wrap(view) }

        var nodes: [StudioViewLabels.Node] { StudioViewLabels.nodes(window) }
        var labels: [String] { nodes.map(\.label) }

        func wait(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<150 {
                hosting.layoutSubtreeIfNeeded()
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }
    }

    @Test(arguments: [ArtifactKind.document, .table, .web, .image])
    func 같은_두_판은_같다고_알린다(kind: ArtifactKind) async {
        let host = Host(ArtifactDiffView(kind: kind, old: "가,나\n1,2", new: "가,나\r\n1,2"))
        defer { host.window.close() }
        #expect(await host.wait { host.labels.contains("두 판의 내용이 같아요") })
    }

    @Test func 코드는_접힌_줄을_눌러_펼친다() async throws {
        let old = (1...40).map { "line \($0)" }
        var new = old
        new[19] = "changed 20"
        let host = Host(ArtifactDiffView(kind: .web, old: old.joined(separator: "\n"), new: new.joined(separator: "\n")))
        defer { host.window.close() }
        #expect(await host.wait { host.labels.contains("추가된 20번째 줄: changed 20") })
        #expect(host.labels.contains("삭제된 20번째 줄: line 20"))
        #expect(host.labels.contains("17번째 줄: line 17"))
        #expect(!host.labels.contains("16번째 줄: line 16"))
        // 앞은 16줄, 뒤는 17줄이 접힌다.
        let folds = host.nodes.filter { $0.identifier == "artifact.diff.unfold" }
        #expect(folds.map(\.label) == ["같은 줄 16개", "같은 줄 17개"])
        let target = try #require(folds.first).element
        #expect(inNestedRunLoop { AXUIElementPerformAction(target, kAXPressAction as CFString) } == .success)
        #expect(await host.wait { host.labels.contains("16번째 줄: line 16") })
        #expect(host.nodes.filter { $0.identifier == "artifact.diff.unfold" }.map(\.label) == ["같은 줄 17개"])
    }

    @Test func 표는_바뀐_칸의_옛_값과_새_값을_읽어_준다() async {
        let host = Host(ArtifactDiffView(kind: .table, old: "모델,가격\nA,219\nB,168", new: "모델,가격,평\nA,225,좋음\nB,168,\nC,99,"))
        defer { host.window.close() }
        #expect(await host.wait { host.labels.contains("삭제: 219, 추가: 225") })
        #expect(host.labels.contains("추가된 열: 평"))
        #expect(host.labels.filter { $0 == "추가된 줄" }.count == 1)
        #expect(!host.labels.contains("삭제된 줄"))
    }

    /// 오래 걸리는 비교를 시작한 뒤 바로 다른 판을 고른다.
    @Test func 판을_빨리_바꾸면_늦은_결과를_버린다() async {
        let big = { (mark: String) in (1...3_000).map { "\(mark) \($0)" }.joined(separator: "\n") }
        let host = Host(ArtifactDiffView(kind: .web, old: big("old"), new: big("new")))
        defer { host.window.close() }
        host.hosting.layoutSubtreeIfNeeded()
        await Task.yield()
        host.show(ArtifactDiffView(kind: .web, old: "first", new: "second"))
        #expect(await host.wait { host.labels.contains("추가된 1번째 줄: second") })
        try? await Task.sleep(for: .milliseconds(600))
        #expect(host.labels.contains("추가된 1번째 줄: second"))
        #expect(!host.labels.contains("삭제된 1번째 줄: old 1"))
    }

    /// 확대와 좁은 창에서도 그려지고, 창보다 커지지 않는다.
    @Test(arguments: [ArtifactKind.document, .table, .web], [(CGFloat(860), 100), (420, 100), (860, 200)])
    func 창에_맞춰_그린다(kind: ArtifactKind, size: (width: CGFloat, zoom: Int)) async {
        let long = String(repeating: "아주 긴 글 ", count: 60)
        let host = Host(ArtifactDiffView(kind: kind, old: "이름,값\n가,1", new: "이름,값\n가,\(long)", zoom: size.zoom), width: size.width)
        defer { host.window.close() }
        #expect(await host.wait { !host.labels.contains("두 판을 비교하는 중") })
        #expect(host.hosting.fittingSize.width <= size.width)
    }
}
