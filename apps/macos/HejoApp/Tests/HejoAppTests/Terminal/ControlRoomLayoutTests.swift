// head-control-room(앱): 관제실 칸의 크기·자르기와 GATES 열 배치(REQ-TWR-02 AC-01·06, 시험 T-APP-01·07).
// 기대값의 원본은 docs/changes/head-control-room/handoff.md 2절(칸 216×138, 위쪽만 자름, 스크롤 밖 고정)과
// 받은 그림의 원본 크기(1482×1062)다. 실제 SwiftUI 뷰를 `NSHostingView`에 올려 잰다(ViewProbe, 창 없음).
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("관제실 칸 배치(head-control-room)")
struct ControlRoomLayoutTests {
    @Test("그림은 칸 폭에 맞추고 아래에 붙여 위쪽만 잘린다")
    func imageCropsTopOnly() {
        // `imageRect`는 y가 위로 커지는 좌표다(AppKit).
        let box = CGRect(x: 0, y: 0, width: 216, height: 138)
        let image = OfficeLayout.imageRect(inBox: box)
        let expectedHeight = 216 * 1062.0 / 1482.0
        #expect(abs(image.width - 216) < 0.01 && abs(image.minX) < 0.01)
        #expect(abs(image.height - expectedHeight) < 0.01)
        #expect(abs(image.minY - box.minY) < 0.01, "아래 변이 칸 아래 변에 붙는다(책상 앞쪽 보존)")
        #expect(image.maxY > box.maxY, "넘친 부분은 위쪽에만 있다")
    }

    @Test("칸은 열 폭 216에서 높이 138이다")
    func boxHeight() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let height = ViewProbe.fittingHeight(of: ControlRoomBox(model: harness.model), width: TerminalColumnLayout.gatesWidth)
        #expect(TerminalColumnLayout.gatesWidth == 216)
        #expect(height == ControlRoomBox.height && ControlRoomBox.height == 138)
    }

    @Test("최소 창 높이에서도 GATES 목록이 한 줄 이상 보이고, 칸을 숨기면 그만큼 올라간다")
    func gatesKeepRoomAtMinimumHeight() async throws {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        // 열 높이 = 최소 창 높이 − 위쪽 막대 − 위·아래 여백 − 활주로 줄(TerminalRootView.chat과 같은 셈).
        // 위쪽 막대 56, 위 여백 16, 아래 여백 24, 활주로와의 간격 16.
        let column = TerminalWindowPolicy.minimumContentHeight - 56 - 16 - 24 - 16 - RunwayLayout.height
        let shown = try listTop(GatesView(model: model).memoryPhotos(), height: column)
        harness.change(ControlRoomPreferences.visibleKey, to: false)
        let hidden = try listTop(GatesView(model: model).memoryPhotos(), height: column)
        #expect(abs((shown - hidden) - (ControlRoomBox.height + 12)) < 1, "칸(138)과 아래 간격(12)만큼 목록이 내려간다")
        let project = try #require(model.projects.items.first)
        let row = ViewProbe.fittingHeight(of: GateBox(project: project, position: 1, isCurrent: false, isPinned: false),
                                          width: TerminalColumnLayout.gatesWidth)
        #expect(row == 72)
        #expect(column - shown >= row, "남은 높이(\(column - shown))에 게이트 상자(\(row))가 한 줄 이상 들어간다")
    }

    /// GATES 열을 고정 크기로 그렸을 때 스크롤 영역(프로젝트 목록)의 위쪽 y(위에서부터).
    private func listTop<V: View>(_ view: V, height: CGFloat) throws -> CGFloat {
        let root = AnyView(view.frame(width: TerminalColumnLayout.gatesWidth, height: height)
            .environment(\.agentPhotoStore, AgentPhotoStore(keys: GatePhotoKeys()))
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: TerminalColumnLayout.gatesWidth, height: height)
        hosting.layoutSubtreeIfNeeded()
        let scroll = try #require(findScroll(in: hosting))
        let frame = scroll.convert(scroll.bounds, to: hosting)
        return hosting.isFlipped ? frame.minY : height - frame.maxY
    }

    private func findScroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let found = findScroll(in: child) { return found } }
        return nil
    }
}

/// 관제 기록부는 헤드 기억 본문(개인 칸)을 메모리에만 둔다(REQ-TWR-05 AC-05, 시험 T-MEM-02, 증거 수준 1: 소스 검사).
/// 기록부 폴더의 모든 소스에서 주석을 뺀 코드에 저장·기록·복사 경로가 없어야 한다.
@Suite("관제 기록부 저장 금지(head-control-room)")
struct HeadMemoryPersistenceTests {
    static let forbidden = [
        "UserDefaults", "@AppStorage", "@SceneStorage", "FileManager", "write(to:", "print(", "NSLog", "os_log", "Logger",
        "NSPasteboard",
    ]

    @Test("HeadMemory 폴더의 코드는 UserDefaults·파일·로그·붙여넣기 판을 쓰지 않는다")
    func headMemoryKeepsContentInMemory() throws {
        let folder = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HeadMemory")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 4)
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
                .joined(separator: "\n")
            for word in Self.forbidden {
                #expect(!code.contains(word), "\(file.lastPathComponent)에 \(word)")
            }
        }
    }
}
