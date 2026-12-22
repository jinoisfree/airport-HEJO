import AppKit
import HejoCore

enum ArtifactExportOption: String, CaseIterable, Identifiable, Sendable {
    case copyText, copyTable, copyImage
    case pdf, word, markdown, excel, csv, webImage, html, png, svg
    case original, openElsewhere, print

    var id: String { rawValue }
    var title: String { rawValue }
}

/// 내보낸 결과. 화면은 `message`를 알림으로 보인다.
struct ArtifactExportResult: Equatable, Sendable {
    var message: String
    /// 저장한 파일. 복사·인쇄는 `nil`.
    var url: URL?
}

/// 결과물을 클립보드·파일·인쇄로 내보낸다. 디스크에는 사용자가 저장한 것만 남는다.
@MainActor
struct ArtifactExporter {
    /// 저장하는 폴더. 같은 이름이 있으면 덮어쓰지 않고 번호를 붙인다.
    var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    var pasteboard = NSPasteboard.general

    static func options(for artifact: Artifact) -> [ArtifactExportOption] { [] }

    func run(_ option: ArtifactExportOption, artifact: Artifact, content: ArtifactContent,
             file: @MainActor () async throws -> Data) async throws -> ArtifactExportResult { .init(message: "") }

    /// 고른 것들을 압축 파일 하나로 저장한다.
    func archive(_ artifacts: [Artifact], model: any ArtifactScreenModel) async throws -> ArtifactExportResult { .init(message: "") }
}
