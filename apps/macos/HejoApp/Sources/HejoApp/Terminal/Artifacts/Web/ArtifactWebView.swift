import AppKit
import SwiftUI
import WebKit

/// 직원이 만든 웹페이지를 격리해서 보인다. 스크립트는 돌지만 인터넷·파일·대화에 닿지 못한다(계약 1.11).
/// 격리 규칙을 만들지 못하면 열지 않고 코드를 보인다.
struct ArtifactWebView: View {
    static let blockedText = "안전하게 열 수 없어 코드만 보여요"
    static let crashedText = "웹페이지가 멈췄어요"

    let html: String
    var zoom = 100
    /// 시험만 바꾼다.
    var rules: @MainActor () async -> WKContentRuleList? = ArtifactWebIsolation.rules

    private enum Gate {
        case preparing
        case ready(WKContentRuleList)
        case blocked
    }

    @Environment(\.palette) private var palette
    @Local private var gate = Gate.preparing
    /// 웹 프로세스가 죽은 페이지. '다시 열기'를 누르거나 다른 페이지가 오면 새로 연다.
    @Local private var crashed: String? = nil

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                guard case .preparing = gate else { return }
                gate = await rules().map(Gate.ready) ?? .blocked
            }
    }

    @ViewBuilder private var content: some View {
        switch gate {
        case .preparing:
            Color.clear
        case .ready where crashed == html:
            VStack(spacing: 12) {
                Text(Self.crashedText).font(.system(size: 13)).foregroundStyle(palette.dim)
                Button { crashed = nil } label: {
                    Text("다시 열기")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.line))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hejo)
                .accessibilityIdentifier("artifact.web.reopen")
            }
        case .ready(let list):
            ArtifactWebPane(html: html, zoom: zoom, rules: list) { crashed = html }
                .accessibilityLabel("웹페이지")
        case .blocked:
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.blockedText)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.dim)
                    .accessibilityIdentifier("artifact.web.blocked")
                ArtifactWebSource(html: html, zoom: zoom)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

/// 격리된 페이지를 담는 틀. 내용이 바뀌면 웹 보기를 새로 만들고, 같으면 다시 그려져도 그대로 둔다(누른 상태 유지).
private struct ArtifactWebPane: NSViewRepresentable {
    let html: String
    let zoom: Int
    let rules: WKContentRuleList
    let onCrash: () -> Void

    @MainActor
    final class Coordinator {
        var html: String?
        var page: ArtifactWebPage?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ holder: NSView, context: Context) {
        let now = context.coordinator
        if now.page == nil || now.html != html {
            now.page?.close()
            let page = ArtifactWebPage(rules: rules, size: holder.bounds.size)
            page.webView.autoresizingMask = [.width, .height]
            page.webView.frame = holder.bounds
            holder.addSubview(page.webView)
            now.page = page
            now.html = html
            page.load(html)
        }
        now.page?.onCrash = onCrash
        let scale = CGFloat(zoom) / 100
        if now.page?.webView.pageZoom != scale { now.page?.webView.pageZoom = scale }
    }

    static func dismantleNSView(_ holder: NSView, coordinator: Coordinator) {
        coordinator.page?.close()
        coordinator.page = nil
    }
}

/// 열지 못한 페이지의 원문. 긴 글이라 `NSTextView`로 보인다.
private struct ArtifactWebSource: NSViewRepresentable {
    let html: String
    let zoom: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.textContainerInset = NSSize(width: 24, height: 24)
            text.backgroundColor = NSColor(Color(hex: ArtifactPaper.background))
            text.textColor = NSColor(Color(hex: ArtifactPaper.ink))
            text.setAccessibilityLabel("웹페이지 코드")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        if text.string != html { text.string = html }
        let size = 12.5 * CGFloat(zoom) / 100
        if text.font?.pointSize != size { text.font = .monospacedSystemFont(ofSize: size, weight: .regular) }
    }
}
