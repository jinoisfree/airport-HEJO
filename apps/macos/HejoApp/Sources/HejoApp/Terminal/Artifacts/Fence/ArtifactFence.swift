import HejoCore

/// 직원 답에서 찾은 결과물 하나(규칙은 계약 6절, 사례는 `docs/artifact-fence-cases.json`).
struct ArtifactFenceBlock: Equatable, Sendable {
    var slug: String
    var kind: ArtifactKind
    var title: String
    var note: String
    var content: String
    /// `file`만.
    var path: String?
    /// 펜스 줄을 포함한 원문.
    var raw: String
    /// 표시 없는 HTML·SVG에서 찾았는가.
    var detected: Bool
}

enum ArtifactFenceSegment: Equatable, Sendable {
    case text(String)
    case artifact(ArtifactFenceBlock)
    /// 아직 닫히지 않은 결과물(답이 오는 중).
    case pending(title: String, kind: ArtifactKind)
}

/// 채팅에 그릴 조각.
enum ArtifactChatPiece: Equatable, Sendable {
    case markdown(String)
    case chip(ArtifactChipModel)
}

struct ArtifactChipModel: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case saved(artifactID: String, version: Int)
        case making
        /// 파일 사본을 만들지 못했다.
        case fileMissing
    }

    var title: String
    var kind: ArtifactKind
    var state: State
}

enum ArtifactFence {
    static func segments(_ text: String) -> [ArtifactFenceSegment] { [.text(text)] }

    /// 직원 답 하나를 채팅 조각으로. 저장되지 않은 것은 원문 코드로 남긴다.
    static func pieces(_ text: String, artifacts: [MessageArtifact], streaming: Bool) -> [ArtifactChatPiece] { [.markdown(text)] }

    /// 결과물을 뺀 글(긴 글 판정, 펫 미리보기).
    static func plainText(_ text: String) -> String { text }
}
