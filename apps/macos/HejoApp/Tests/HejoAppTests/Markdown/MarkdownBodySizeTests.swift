// HEJO v1-1 신규(갈래 FONT, REQ-HV11-14 AC-01·03). 저장된 본문 글자 크기가 서식 렌더러의 본문·제목·코드·표에 같은 비율로 걸리고,
// 이미 그려진 말풍선도 화면을 새로 만들지 않고 곧바로 다시 그려지는지 단정한다. 격리된 UserDefaults 도메인만 쓴다.
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite struct MarkdownBodySizeTests {
    private let theme = MarkdownTheme.dark
    private let reference = MarkdownMetrics.referenceBodySize

    private func isolatedDefaults() -> (UserDefaults, () -> Void) {
        let name = "hejo.test.markdown.bodySize." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    private func text(_ source: String, _ sizes: BodyTextSizeSource) -> FormattedMessageText {
        FormattedMessageText(source: source, style: MessageTextStyle(scheme: .dark), sizeSource: sizes, onMention: { _ in }, onFlight: { _ in })
    }

    private func firstSize(_ runs: [MarkdownInline], _ role: MarkdownTextRole, bodySize: CGFloat) -> Double {
        let attributed = MarkdownStyler.attributed(runs, role: role, bodySize: bodySize, theme: theme)
        return attributed.runs.first.flatMap { $0[MarkdownSpanSpecKey.self] }?.size ?? -1
    }

    private func codeSize(_ code: String, bodySize: CGFloat) -> Double {
        MarkdownStyler.code(code, bodySize: bodySize, theme: theme).runs.first.flatMap { $0[MarkdownSpanSpecKey.self] }?.size ?? -1
    }

    /// 본문·제목(1–3)·인라인 코드·코드 블록·표 머리·표 칸의 글자 크기.
    private func sizes(bodySize: CGFloat) -> [String: Double] {
        let blocks = MarkdownParser.parse("""
        # 제목1

        ## 제목2

        ### 제목3

        본문 `코드`

        | 머리 | 둘 |
        | --- | --- |
        | 칸 | 둘 |
        """)
        var out: [String: Double] = ["codeBlock": codeSize("let a = 1", bodySize: bodySize)]
        for block in blocks {
            switch block {
            case .heading(let level, let content): out["h\(level)"] = firstSize(content, .heading(level), bodySize: bodySize)
            case .paragraph(let runs):
                out["body"] = firstSize(runs, .body, bodySize: bodySize)
                let attributed = MarkdownStyler.attributed(runs, role: .body, bodySize: bodySize, theme: theme)
                out["inlineCode"] = attributed.runs.compactMap { $0[MarkdownSpanSpecKey.self] }.first(where: \.mono)?.size ?? -1
            case .table(let table):
                out["tableHeader"] = firstSize(table.header[0], .tableHeader, bodySize: bodySize)
                out["tableCell"] = firstSize(table.rows[0][0], .tableCell, bodySize: bodySize)
            default: break
            }
        }
        return out
    }

    // AC-01: 저장값 15일 때 렌더러가 쓰는 본문 크기는 15이고, 본문·제목·코드·표 글자가 모두 기본의 15/13.5배다.
    @Test func size15ScalesBodyHeadingCodeAndTableProportionally() {
        let (defaults, cleanup) = isolatedDefaults(); defer { cleanup() }
        BodyTextSize.write(.large, to: defaults)
        let source = BodyTextSizeSource(defaults: defaults, center: .default)
        let view = text("본문", source)
        #expect(view.effectiveBodySize == 15)
        let base = sizes(bodySize: reference)
        let large = sizes(bodySize: view.effectiveBodySize)
        #expect(base.count == 8 && Set(base.keys) == Set(large.keys))
        #expect(base["body"] == 13.5 && base["h1"] == 18 && base["tableCell"] == 12.5 && base["codeBlock"] == 12)
        for (key, value) in base {
            let expected = value * 15 / 13.5
            #expect(abs((large[key] ?? -1) - expected) < 0.0001, "\(key): \(large[key] ?? -1) ≠ \(expected)")
        }
        // 네 선택지 모두 같은 규칙(기준 × 저장값/13.5)을 따른다.
        for choice in BodyTextSize.allCases {
            BodyTextSize.write(choice, to: defaults)
            #expect(abs(view.effectiveBodySize - CGFloat(choice.rawValue)) < 0.0001)
        }
    }

    // AC-03: 저장값이 없거나 기본(13.5)이면 렌더러 본문 크기는 서식 값 그대로(기존 서식 시험과 같은 13.5)다.
    // 다른 본문 크기를 준 서식 값(`MessageTextStyle.bodySize`)에는 같은 비율이 곱해진다(두 번째 크기 원본이 없다).
    @Test func defaultKeepsReferenceAndStyleSizeIsMultiplied() {
        let (defaults, cleanup) = isolatedDefaults(); defer { cleanup() }
        let source = BodyTextSizeSource(defaults: defaults, center: .default)
        #expect(source.size == .standard && source.scale == 1)
        #expect(text("본문", source).effectiveBodySize == reference)
        let custom = FormattedMessageText(source: "본문", style: MessageTextStyle(bodySize: 27), sizeSource: source, onMention: { _ in }, onFlight: { _ in })
        #expect(custom.effectiveBodySize == 27)
        BodyTextSize.write(.large, to: defaults)
        #expect(abs(custom.effectiveBodySize - 30) < 0.0001)
        defaults.set("17", forKey: BodyTextSize.key) // 잘못된 값 → 기본
        #expect(text("본문", source).effectiveBodySize == reference)
    }

    /// 크기를 정하지 않은(가로로 펼친) 호스팅 뷰. 같은 호스팅 뷰를 계속 쓴다.
    private func host(_ view: some View) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(
            view.fixedSize()
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, true)))
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    /// 같은 호스팅 뷰를 바로 다시 배치하고 크기를 읽는다(보기는 새로 만들지 않는다).
    private func relayout(_ hosting: NSHostingView<AnyView>) -> CGSize {
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    private func matches(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5 }

    /// 다시 배치한 크기가 `target`과 같아질 때까지만 기다린다. 먼저 런루프 없이 바로 다시 배치해 보고,
    /// 아직이면 막지 않는 런루프 한 바퀴(`before: Date()`)씩만 돌려 조건을 만족하는 즉시 끝낸다(고정 시간 대기 없음, 상한 1초).
    private func relayout(_ hosting: NSHostingView<AnyView>, until target: CGSize) -> CGSize {
        var size = relayout(hosting)
        let deadline = Date().addingTimeInterval(1)
        while !matches(size, target), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date())
            size = relayout(hosting)
        }
        return size
    }

    // AC-01 즉시 반영: 표가 든 메시지를 이미 그려 둔 화면에서 저장값을 13.5 → 15로 바꾸면, 보기를 새로 만들지 않아도
    // 그 메시지의 본문과 표 글자가 15 기준으로 다시 그려진다(처음부터 15로 그린 것과 크기가 같다). 되돌리면 원래 크기로 돌아온다.
    @Test func renderedMessageWithTableRedrawsImmediately() {
        let (defaults, cleanup) = isolatedDefaults(); defer { cleanup() }
        let (fresh15Defaults, cleanup15) = isolatedDefaults(); defer { cleanup15() }
        BodyTextSize.write(.standard, to: defaults)
        BodyTextSize.write(.large, to: fresh15Defaults)
        let live = BodyTextSizeSource(defaults: defaults, center: .default)
        let fresh = BodyTextSizeSource(defaults: fresh15Defaults, center: .default)

        let message = """
        표 아래 본문 한 줄입니다 길게 써서 폭을 정합니다

        | 고객 | 마지막 글 | 상태 |
        | --- | --- | --- |
        | taimi_liu | 12/11 08:17 | 답함 |
        """
        let tableOnly = """
        | 고객 | 마지막 글 | 상태 |
        | --- | --- | --- |
        | kingmanwong_424_long_customer_name | 12/10 20:50 | 대기 |
        """
        for source in [message, tableOnly] {
            let hosting = host(text(source, live))
            let before = hosting.fittingSize
            let expected15 = host(text(source, fresh)).fittingSize
            #expect(expected15.width > before.width && expected15.height > before.height)

            defaults.set(15.0, forKey: BodyTextSize.key) // 설정 창이 쓰는 것과 같은 저장(보기는 다시 만들지 않는다)
            #expect(live.size == .large) // 변경 알림은 같은 스레드에서 곧바로 처리된다
            let after = relayout(hosting, until: expected15)
            #expect(abs(after.width - expected15.width) < 0.5, "폭 \(after.width) ≠ \(expected15.width)")
            #expect(abs(after.height - expected15.height) < 0.5, "높이 \(after.height) ≠ \(expected15.height)")

            defaults.set(13.5, forKey: BodyTextSize.key)
            #expect(live.size == .standard)
            #expect(matches(relayout(hosting, until: before), before))
        }
    }
}
