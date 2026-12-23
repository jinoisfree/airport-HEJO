import Foundation
import SwiftUI
import Testing

@testable import HejoApp

/// 직원 사진 열쇠가 없는 메모리 저장소. 실제 키체인을 읽지 않게 `agentPhotoStore`에 넣는다.
struct NoPhotoKeys: AgentPhotoKeys {
    func read(account: String) async throws -> Data? { nil }
    func insert(_ key: Data, account: String) async throws { Issue.record("사진 키 생성 시도") }
}

extension TerminalDependencies {
    /// 터미널 전체를 띄우는 시험은 이것을 붙인다.
    @MainActor func memoryPhotos() -> Self {
        var copy = self
        copy.agentPhotos = AgentPhotoStore(keys: NoPhotoKeys())
        return copy
    }
}

extension View {
    /// 직원 사진이 있는 화면을 터미널 없이 그리는 시험은 이것을 붙인다.
    func memoryPhotos() -> some View { environment(\.agentPhotoStore, AgentPhotoStore(keys: NoPhotoKeys())) }
}
