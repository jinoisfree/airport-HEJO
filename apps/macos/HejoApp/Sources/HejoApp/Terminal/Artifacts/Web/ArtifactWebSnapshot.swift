import AppKit

/// 같은 격리로 웹페이지를 그림으로 찍는다. 한 번에 하나씩, 3초 안에. 찍지 못하면 `nil`.
@MainActor
enum ArtifactWebSnapshot {
    /// 카드용 작은 그림. `key`(아티팩트 id와 판)로 최대 60장을 메모리에 둔다.
    static func thumbnail(key: String, html: String) async -> NSImage? { nil }

    /// 저장용: 폭 `width`로 페이지 전체를 찍는다.
    static func full(html: String, width: CGFloat) async -> NSImage? { nil }

    /// 연결이 바뀌었을 때 비운다.
    static func clear() {}
}
