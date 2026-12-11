// 갈래 B 시험 도구: 탑승권 머리를 메모리에서만 그려 크기·화소·접근성 요소를 읽는다(창은 화면에 띄우지 않는다).
import AppKit
import HejoCore
import SwiftUI

@testable import HejoApp

/// 시험용 값(실제 서버와 무관한 짧은 literal).
enum HeaderSample {
    static let ts = "2026-01-01T00:00:00Z"

    static func topic(title: String = "테스트", code: String = "HJ001", status: TopicStatus = .departed, archived: Bool = false, source: String? = nil) -> Topic {
        Topic(
            id: "topic_a", projectID: "proj_a", title: title, flightNo: 1, flightCode: code, status: status, archived: archived,
            agents: ["atlas"], createdAt: ts, updatedAt: ts,
            origin: source.map { TopicOrigin(kind: "customer", source: $0, hermesSessionID: "sess_example") })
    }

    static func project(name: String = "flowave") -> Project {
        Project(id: "proj_a", name: name, status: .open, topicCount: 1, members: [member()], createdAt: ts, updatedAt: ts)
    }

    static func member(name: String = "Atlas") -> Member {
        Member(profile: "atlas", displayName: name, role: "developer", status: .standby, joinedAt: ts)
    }

    static var noMenu: BoardingPassMenu { BoardingPassMenu(onRename: {}, onArchive: {}) }

    @MainActor
    static func header(
        topic: Topic = topic(), project: Project? = project(), recipient: Member? = member(), originBadge: String? = nil,
        onCopy: @escaping () -> Void = {}, menu: BoardingPassMenu = noMenu
    ) -> BoardingPassHeader {
        BoardingPassHeader(
            topic: topic, project: project, gateCode: "G1", recipient: recipient, status: topic.status,
            originBadge: originBadge, onCopy: onCopy, menu: menu)
    }
}

/// `width`×`height`를 제안받았을 때 자식이 정한 크기를 적는 레이아웃.
final class HeaderSizeSink: @unchecked Sendable {
    var size: CGSize = .zero
}

struct HeaderReportLayout: Layout {
    let sink: HeaderSizeSink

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

@MainActor
enum HeaderProbe {
    static let darkPalette = TerminalPalette.make(isDark: true)

    private static func dressed<V: View>(_ view: V, dark: Bool) -> some View {
        view.environment(\.palette, TerminalPalette.make(isDark: dark)).environment(\.hejoReduceMotion, true)
    }

    /// 고정 폭에서 뷰가 스스로 정하는 높이.
    static func fittingHeight<V: View>(of view: V, width: CGFloat, dark: Bool = true) -> CGFloat {
        let hosting = NSHostingView(rootView: AnyView(dressed(view.frame(width: width), dark: dark)))
        return hosting.fittingSize.height
    }

    /// 제약 없는 자연 크기.
    static func naturalSize<V: View>(of view: V, dark: Bool = true) -> CGSize {
        NSHostingView(rootView: AnyView(dressed(view.fixedSize(), dark: dark))).fittingSize
    }

    /// `width`×`height` 칸을 제안했을 때 뷰가 정한 크기(남는 높이를 차지하는지 본다).
    static func reportedSize<V: View>(of view: V, width: CGFloat, height: CGFloat) -> CGSize {
        let sink = HeaderSizeSink()
        let root = AnyView(dressed(HeaderReportLayout(sink: sink) { view }.frame(width: width, height: height), dark: true))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.layoutSubtreeIfNeeded()
        return sink.size
    }

    /// 채팅 카드 바탕 위에 머리를 그린 RGBA 화소(배율 1, 원점 왼쪽 위).
    static func render<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> RGBAImage? {
        let palette = darkPalette
        let content = dressed(view.frame(width: width, height: height).background(palette.cardBackground), dark: true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return RGBAImage(image)
    }
}

/// 8비트 RGBA 화소 묶음.
struct RGBAImage {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        bytes = data
    }

    /// (x, y) 화소의 0xRRGGBB(y는 위에서부터).
    func rgb(_ x: Int, _ y: Int) -> UInt32 {
        let i = (y * width + x) * 4
        return UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
    }

    /// 두 색이 채널마다 `tolerance` 안에서 같은지.
    static func close(_ a: UInt32, _ b: UInt32, tolerance: Int = 4) -> Bool {
        for shift in [16, 8, 0] {
            let ca = Int((a >> UInt32(shift)) & 0xFF)
            let cb = Int((b >> UInt32(shift)) & 0xFF)
            if abs(ca - cb) > tolerance { return false }
        }
        return true
    }
}

/// 머리 소스 글(접근성 수식어가 남아 있는지 보는 검사용. 창 없는 시험에서는 SwiftUI가 접근성 트리를 만들지 않는다).
enum HeaderSource {
    static func text() throws -> String {
        let url = URL(fileURLWithPath: #filePath)   // …/Tests/HejoAppTests/Header/HeaderProbe.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }
}
