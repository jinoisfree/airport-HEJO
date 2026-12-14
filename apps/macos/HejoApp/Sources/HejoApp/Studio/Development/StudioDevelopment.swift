import Foundation

// 예전 계획·구현 단계 실행기는 제거했다. 개발 작업은 StudioWorkspaceModel이 서버의 /studio/jobs로만 다룬다.
// 아래 둘은 이 폴더 밖 코드가 쓰는 공용 조각이라 남긴다.

/// 응답을 잃은 게스트 작업은 원래 작업을 조회해서만 되찾는다(Studio/Shared의 헬퍼 실행기가 따른다).
protocol StudioRecovery: StudioExecutor {
    func recover(id: UUID, inputHash: Data) async throws -> StudioResult
}

enum StudioDevelopment {
    /// 첨부 글 검사(Studio/Attachments). 자격·주소처럼 보이는 글은 받지 않는다.
    nonisolated static func safe(_ text: String, maxBytes: Int = 8192) -> Bool {
        let denied = #"(?i)api[\s_-]*key|api\s*키|비밀\s*번호|인증\s*키|토큰|쿠키|password|passwd|authorization|bearer|cookie|secret|token|private\s+key|sk-|gh[pousr]_|github_pat_|[a-z0-9_+=/-]{28,}|@|://|\x00"#
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.utf8.count <= maxBytes
            && text.precomposedStringWithCompatibilityMapping.range(of: denied, options: .regularExpression) == nil
    }
}
