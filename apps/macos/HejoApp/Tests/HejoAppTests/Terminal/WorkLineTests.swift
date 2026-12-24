// 작업 줄(H4): 경과 시간 배치(REQ-HV11-01)와 진행 과정 표시(REQ-HV11-02)의 문구·지나간 단계·S15 세 모드.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private func step(
    _ id: String, kind: ActivityKind = .tool, name: String, context: String? = nil, state: ActivityState = .done, second: Int = 0
) -> Activity {
    let start = String(format: "2026-01-01T00:00:%02dZ", second)
    let end = state == .running ? nil : String(format: "2026-01-01T00:00:%02dZ", second + 2)
    return Activity(
        id: id, kind: kind, name: name, label: kind == .thinking ? "생각 중" : name, context: context, state: state,
        startedAt: start, endedAt: end)
}

/// 시험마다 따로 쓰는 UserDefaults(실제 설정을 건드리지 않는다).
private func preferences(_ mode: ToolDisplayMode) -> (ChatPreferences, () -> Void) {
    let (defaults, _, cleanup) = TestDefaults.make("workline")
    defaults.set(mode.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
    return (ChatPreferences(defaults: defaults), cleanup)
}

@MainActor @Suite struct WorkLineTests {
    // MARK: REQ-HV11-01 경과 시간 배치

    // AC-01: 경과 시간은 글 바로 오른쪽 6pt에 붙고, 글이 길어지면 그만큼 오른쪽으로 밀린다.
    @Test func elapsedSitsSixPointsAfterText() {
        let short = WorkLineMetrics.frames(text: 100, trailing: 30, available: 300)
        #expect(short.textWidth == 100)
        #expect(short.trailingX == 106)
        #expect(short.contentWidth == 136)
        let longer = WorkLineMetrics.frames(text: 180, trailing: 30, available: 300)
        #expect(longer.trailingX == 186)
        #expect(WorkLineMetrics.gap == 6)
    }

    // AC-02: 글이 줄 폭을 넘으면 글만 줄이고 경과 시간은 온전히 줄 안에 남는다.
    @Test func longTextTruncatesButElapsedStaysWhole() {
        let frames = WorkLineMetrics.frames(text: 900, trailing: 34, available: 300)
        #expect(frames.textWidth == 260)   // 300 − 경과 34 − 간격 6
        #expect(frames.trailingX + 34 == 300)
        #expect(frames.contentWidth == 300)
        // 줄이 경과 시간보다 좁아도 음수 폭은 없다.
        let tiny = WorkLineMetrics.frames(text: 50, trailing: 40, available: 20)
        #expect(tiny.textWidth == 0)
        // 경과 시간이 없으면 간격도 없다.
        #expect(WorkLineMetrics.frames(text: 80, trailing: 0, available: 300).contentWidth == 80)
    }

    // 실제 배치: 글(첫 자식) 뒤 6pt에 꼬리표가 놓이고, 긴 글에서도 한 줄 높이로 줄 폭 안에 들어간다.
    @Test func trailingTagLayoutPlacesTagAfterText() {
        let short = TrailingTagLayout { Text("생각 중").font(.system(size: 11)); Text("12초").font(.mono(10)) }
        let textWidth = ViewProbe.naturalWidth(of: Text("생각 중").font(.system(size: 11)))
        let tagWidth = ViewProbe.naturalWidth(of: Text("12초").font(.mono(10)))
        let frames = WorkLineMetrics.frames(text: textWidth, trailing: tagWidth, available: 300)
        #expect(abs(frames.contentWidth - (textWidth + 6 + tagWidth)) < 0.5)
        #expect(ViewProbe.reportedSize(of: short, proposedWidth: 300).width == 300)

        let long = String(repeating: "도구 사용 중 · 아주 긴 이름 ", count: 20)
        let row = TrailingTagLayout { Text(long).font(.system(size: 11)).lineLimit(1); Text("1분 5초").font(.mono(10)) }
        let size = ViewProbe.reportedSize(of: row, proposedWidth: 240)
        #expect(size.width == 240)
        #expect(size.height < 20, "말줄임으로 한 줄이다: \(size.height)")
    }

    // MARK: REQ-HV11-02 AC-01·05·06 문구

    @Test func activityWording() {
        #expect(ActivityText.line(for: step("t", kind: .thinking, name: "thinking", state: .running)) == "생각 중")
        #expect(ActivityText.line(for: step("t", name: "terminal", context: "ls -la")) == "도구 사용 중 · terminal · ls -la")
        #expect(ActivityText.line(for: step("t", name: "terminal", context: "ls -la"), detail: false) == "도구 사용 중 · terminal")
        var labeled = step("t", name: "web_search")
        labeled.label = "웹 검색"
        #expect(ActivityText.line(for: labeled) == "도구 사용 중 · 웹 검색")
        // 스킬 이름은 context에서만: 있음 / 없음 / 빈 글 / ` → ` 포함 / 40자 초과.
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view", context: "alpha")) == "스킬 읽는 중 · alpha")
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view")) == "스킬 읽는 중")
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view", context: "  ")) == "스킬 읽는 중")
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_manage", context: "  beta   kit  → refs/notes.md"))
            == "스킬 읽는 중 · beta kit · refs/notes.md")
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view", context: "beta → notes.md"), detail: false)
            == "스킬 읽는 중 · beta")
        let longName = String(repeating: "가", count: 41)
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view", context: longName))
            == "스킬 읽는 중 · " + String(repeating: "가", count: 39) + "…")
        let exact = String(repeating: "나", count: 40)
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skill_view", context: exact)) == "스킬 읽는 중 · " + exact)
        // 그 밖의 skill* 도구.
        #expect(ActivityText.line(for: step("s", kind: .skill, name: "skills_list", context: "all")) == "스킬 확인 중 · skills_list")
    }

    // 브라우저 도구는 이름 대신 `브라우저 조작 중 · 설명`. 상태와 상관없이 작업 줄 문구는 같다.
    @Test func browserWording() {
        for state in [ActivityState.running, .done, .failed] {
            let activity = step("b", name: "browser_exec", context: "날짜 고르는 중", state: state)
            #expect(ActivityText.line(for: activity) == "브라우저 조작 중 · 날짜 고르는 중")
            #expect(ActivityText.line(for: activity, detail: false) == "브라우저 조작 중")
            let vault = step("v", name: "browser_vault", context: "카드", state: state)
            #expect(ActivityText.line(for: vault) == "저장된 로그인·카드 입력 중")
        }
        #expect(ActivityText.line(for: step("b", name: "browser_snapshot")) == "브라우저 조작 중")
        // 입력한 글은 설명이 아니다.
        #expect(ActivityText.line(for: step("b", name: "browser_type", context: "홍길동")) == "브라우저 조작 중")
        // `browser_`로 시작하지 않으면 그대로다.
        #expect(ActivityText.line(for: step("b", name: "hejo_browser", context: "https://example.com"))
            == "도구 사용 중 · hejo_browser · https://example.com")
    }

    @Test(arguments: [
        "3월 5일 (왕복) 선택", "'다음' 버튼 누르기", "KTX(서울) 예매 화면 여는 중", "example.com에서 가격 비교", "[MacBook] 날짜 고르는 중",
        "Pick a date", "Check today's price",
    ])
    func browserKeepsReadableSummary(_ context: String) {
        #expect(ActivityText.line(for: step("b", name: "browser_exec", context: context)) == "브라우저 조작 중 · " + context)
    }

    @Test(arguments: ["# 날짜 고르는 중", "## 날짜 고르는 중", "// 날짜 고르는 중"])
    func browserShowsCommentWithoutMark(_ context: String) {
        #expect(ActivityText.line(for: step("b", name: "browser_exec", context: context)) == "브라우저 조작 중 · 날짜 고르는 중")
    }

    @Test(arguments: [
        "https://example.com", "example.com", "example.com/path?q=1", "예약 화면 example.com/path 열기", "127.0.0.1:80/a", "localhost:8080",
        "about:blank", "# https://example.com/path", "new_tab('https://example.com')", "print(page_info())", "x = 3", "a; b", "wait_for_load",
        "document.title[0]", "\"확인\"", "#submit", ".price", "@e5", "button#submit", "//div/a", "  ", "#",
    ])
    func browserHidesCodeAndAddress(_ context: String) {
        #expect(ActivityText.line(for: step("b", name: "browser_exec", context: context)) == "브라우저 조작 중")
    }

    // MARK: REQ-HV11-02 AC-02 지나간 단계

    @Test func pastStepsKeepThreeMostRecentFinishedInStartOrder() {
        let (prefs, cleanup) = preferences(.detailed); defer { cleanup() }
        let activities = [
            step("a1", name: "tool_1", second: 1),
            step("th", kind: .thinking, name: "thinking", second: 2),
            step("a2", name: "tool_2", second: 3),
            step("a3", kind: .skill, name: "skill_view", context: "alpha", second: 5),
            step("a4", name: "tool_4", second: 7),
            step("a5", name: "tool_5", state: .running, second: 9),
        ]
        let steps = prefs.workSteps(activities: activities)
        #expect(steps.steps.map(\.id) == ["a2", "a3", "a4"])
        #expect(steps.steps.map(\.text) == ["도구 사용 중 · tool_2", "스킬 읽는 중 · alpha", "도구 사용 중 · tool_4"])
        #expect(steps.steps.allSatisfy { $0.trailing == "2초" && !$0.failed })
        #expect(steps.earlierCount == 1)
        #expect(steps.earlierText == "이전 1단계")
        #expect(prefs.workLine(activities: activities, hasText: false) == "도구 사용 중 · tool_5")

        // 끝난 단계가 3개 이하면 `이전 N단계` 줄이 없다. 생각은 세지 않는다.
        let few = prefs.workSteps(activities: Array(activities.prefix(4)))
        #expect(few.steps.map(\.id) == ["a1", "a2", "a3"])
        #expect(few.earlierText == nil)
        #expect(prefs.workSteps(activities: [step("th", kind: .thinking, name: "thinking")]) == .empty)
    }

    // AC-04: 실패한 단계는 실패로 구별한다(표시·글).
    @Test func failedStepIsDistinct() {
        let (prefs, cleanup) = preferences(.summary); defer { cleanup() }
        let steps = prefs.workSteps(activities: [
            step("ok", name: "terminal", context: "ls"),
            step("bad", name: "terminal", context: "rm", state: .failed, second: 4),
        ])
        #expect(steps.steps.map(\.failed) == [false, true])
        #expect(steps.steps[1].trailing == "실패 · 2초")
        #expect(steps.steps[0].trailing == "2초")
        #expect(steps.steps[1].text == "도구 사용 중 · terminal")
    }

    // AC-03: S15 세 모드 — 자세히는 요약 포함, 요약은 이름까지, 끔은 지나간 단계 없이 안내만.
    @Test func s15ModesShapeWorkLine() {
        let activities = [
            step("a", name: "web_search", context: "경쟁 비교"),
            step("b", name: "terminal", context: "ls -la", state: .running, second: 4),
        ]
        let (detailed, c1) = preferences(.detailed); defer { c1() }
        #expect(detailed.workSteps(activities: activities).steps.map(\.text) == ["도구 사용 중 · web_search · 경쟁 비교"])
        #expect(detailed.workLine(activities: activities, hasText: false) == "도구 사용 중 · terminal · ls -la")

        let (summary, c2) = preferences(.summary); defer { c2() }
        #expect(summary.workSteps(activities: activities).steps.map(\.text) == ["도구 사용 중 · web_search"])
        #expect(summary.workLine(activities: activities, hasText: false) == "도구 사용 중 · terminal")

        let (off, c3) = preferences(.off); defer { c3() }
        #expect(off.workSteps(activities: activities) == .empty)
        #expect(off.workLine(activities: activities, hasText: false) == "답변을 준비하고 있습니다")
        #expect(off.workLine(activities: activities, hasText: true) == "답변을 작성하고 있습니다")
    }

    // AC-04: 진행 중 활동이 없으면 현행 안내 문구.
    @Test func idleTextWithoutRunningActivity() {
        let (prefs, cleanup) = preferences(.detailed); defer { cleanup() }
        #expect(prefs.workLine(activities: [], hasText: false) == "답변을 준비하고 있습니다")
        #expect(prefs.workLine(activities: [step("a", name: "x")], hasText: true) == "답변을 작성하고 있습니다")
        #expect(ActivityText.stopRequestedText == "중지를 요청했어요")
    }

    // AC-07: 서로 다른 스킬 두 개를 이어 읽을 때 현재 줄은 beta, 지나간 단계 줄은 alpha(자세히는 현재 줄에 ` · notes.md`).
    @Test func consecutiveSkills() {
        let activities = [
            step("s1", kind: .skill, name: "skill_view", context: "alpha", second: 1),
            step("s2", kind: .skill, name: "skill_view", context: "beta → notes.md", state: .running, second: 4),
        ]
        let (summary, c1) = preferences(.summary); defer { c1() }
        #expect(summary.workLine(activities: activities, hasText: false) == "스킬 읽는 중 · beta")
        #expect(summary.workSteps(activities: activities).steps.map(\.text) == ["스킬 읽는 중 · alpha"])
        let (detailed, c2) = preferences(.detailed); defer { c2() }
        #expect(detailed.workLine(activities: activities, hasText: false) == "스킬 읽는 중 · beta · notes.md")
        #expect(detailed.workSteps(activities: activities).steps.map(\.text) == ["스킬 읽는 중 · alpha"])
    }

    // 실제 작업 줄: 지나간 단계가 쌓이면 줄 수만큼 높아지고, 끔이면 한 줄이다.
    @Test func workLineViewGrowsWithPastSteps() {
        let activities = [
            step("a1", name: "tool_1", second: 1), step("a2", name: "tool_2", second: 3),
            step("a3", name: "tool_3", state: .failed, second: 5), step("a4", name: "tool_4", second: 7),
            step("a5", name: "tool_5", state: .running, second: 9),
        ]
        let message = Message(
            id: "m", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas", text: "", state: .streaming,
            createdAt: "2026-01-01T00:00:00Z", activities: activities)
        let (detailed, c1) = preferences(.detailed); defer { c1() }
        let (off, c2) = preferences(.off); defer { c2() }
        let full = ViewProbe.fittingHeight(of: WorkLine(message: message, name: "Atlas", stopRequested: false, preferences: detailed), width: 360)
        let single = ViewProbe.fittingHeight(of: WorkLine(message: message, name: "Atlas", stopRequested: false, preferences: off), width: 360)
        #expect(single > 0 && single < 30, "끔: 한 줄: \(single)")
        #expect(full > single * 3, "이전 1단계 + 지나간 3단계 + 현재 줄: \(full)")
    }

    // MARK: hejo-v1-3 REQ-HV13-02 작업 줄에 직원 그림을 두지 않는다

    // T-B1 (AC-05): 작업 줄 소스에 직원 그림이 남지 않는다.
    @Test func b1_activityViewsHasNoAvatar() throws {
        let source = try SourceFiles.terminalView("ActivityViews.swift")
        #expect(!source.contains("AvatarView"))
    }

    // 번호판 다음의 실행·종료 글은 4 + 36 + 8pt에 맞추고, 활동이 없거나 끈 경우 왼쪽에서 시작한다.
    @Test func b2_gateRowsAlignWhileIdleAndOffStayFlush() throws {
        // (가) 활동이 없는 streaming 메시지: 한 줄, 들여쓰기 0.
        let (detailed, c1) = preferences(.detailed); defer { c1() }
        let (off, c2) = preferences(.off); defer { c2() }
        let idle = Message(
            id: "m0", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas", text: "", state: .streaming,
            createdAt: "2026-01-01T00:00:00Z")
        let idleShot = try #require(WorkLinePixels.capture(WorkLine(message: idle, name: "Atlas", stopRequested: false, preferences: detailed)))
        let idleX = try #require(idleShot.leftmostInkX(), "활동 없는 작업 줄에 글 화소가 있다")
        #expect((3...8).contains(idleX), "활동 없음: 가장 왼쪽 글 화소 x \(idleX)")

        // (나) 활동 5개 + 자세히: 이전 1단계 + 지나간 3단계 + 현재 줄. 활주로와 번호판은 글 측정에서 제외한다.
        let activities = [
            step("a1", name: "tool_1", second: 1), step("a2", name: "tool_2", second: 3),
            step("a3", name: "tool_3", state: .failed, second: 5), step("a4", name: "tool_4", second: 7),
            step("a5", name: "tool_5", state: .running, second: 9),
        ]
        let busy = Message(
            id: "m", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas", text: "", state: .streaming,
            createdAt: "2026-01-01T00:00:00Z", activities: activities)
        let fullShot = try #require(WorkLinePixels.capture(WorkLine(message: busy, name: "Atlas", stopRequested: false, preferences: detailed)))
        // 하단 활주로 26pt, 간격 5pt, 각 번호판 25pt.
        for index in 0..<4 {
            let rowBottom = fullShot.heightPoints - 31 - 30 * index
            let x = try #require(fullShot.leftmostInkX(fromY: rowBottom - 24, untilY: rowBottom, fromX: 43))
            #expect((47...51).contains(x), "아래에서 \(index + 1)번째 행 글 시작점 \(x)")
        }

        // (다) 같은 활동 + 끔: 지나간 단계가 없어 들여쓰지 않는다.
        let offShot = try #require(WorkLinePixels.capture(WorkLine(message: busy, name: "Atlas", stopRequested: false, preferences: off)))
        let offX = try #require(offShot.leftmostInkX(), "끔 작업 줄에 글 화소가 있다")
        #expect((3...8).contains(offX), "끔: 가장 왼쪽 글 화소 x \(offX)")
    }
}

/// 작업 줄을 불투명한 `palette.cardBackground` 바탕 위에 놓은 호스팅 뷰를 비트맵으로 떠서 읽는다(폭 360, 다크).
/// 좌표는 점 단위(왼쪽 위 원점)이고, '글 화소'는 바탕과 밝기((R+G+B)/3, 0~255)가 30 이상 다른 화소다.
@MainActor
private struct WorkLinePixels {
    let rep: NSBitmapImageRep
    let scale: CGFloat
    let background: Double
    let heightPoints: Int

    static func capture<V: View>(_ view: V, width: CGFloat = 360) -> WorkLinePixels? {
        let palette = TerminalPalette.make(isDark: true)
        let hosting = ViewProbe.host(view.background(palette.cardBackground), width: width, dark: true)
        hosting.wantsLayer = true
        hosting.layoutSubtreeIfNeeded()
        guard hosting.bounds.width > 0, hosting.bounds.height > 0,
            let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / hosting.bounds.width
        guard scale > 0 else { return nil }
        // 바탕 밝기: cardBackground(다크 0x1F2126)를 sRGB로 읽은 값.
        guard let bg = NSColor(palette.cardBackground).usingColorSpace(.sRGB) else { return nil }
        let backgroundLevel = Double(bg.redComponent + bg.greenComponent + bg.blueComponent) / 3 * 255
        return WorkLinePixels(
            rep: rep, scale: scale, background: backgroundLevel, heightPoints: Int(hosting.bounds.height.rounded(.down)))
    }

    func brightness(px: Int, py: Int) -> Double? {
        guard let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
        return Double(color.redComponent + color.greenComponent + color.blueComponent) / 3 * 255
    }

    /// `fromY`(점) 아래 띠에서 글 화소가 있는 가장 왼쪽 x(점). 없으면 nil.
    func leftmostInkX(fromY: Int = 0, untilY: Int? = nil, fromX: Int = 0) -> Int? {
        let startRow = max(0, Int((CGFloat(fromY) * scale).rounded(.down)))
        var best: Int?
        let end = min(rep.pixelsHigh, Int(CGFloat(untilY ?? heightPoints) * scale))
        guard startRow < end else { return nil }
        for py in startRow..<end {
            for px in Int(CGFloat(fromX) * scale)..<rep.pixelsWide {
                if let best, px >= best { break }
                guard let level = brightness(px: px, py: py), abs(level - background) >= 30 else { continue }
                best = px
                break
            }
        }
        return best.map { Int((CGFloat($0) / scale).rounded(.down)) }
    }
}
