// HEJO v1 7단계 신규(갈래 S). 프로젝트 탭(S23·S24): 새 프로젝트 기본 폴더(플러그인 DB `meta`)와 보관한 주제 복원.
import Foundation

@MainActor
final class ProjectSettingsModel: ObservableObject {
    private let api: any SettingsServerAPI
    /// 이 Mac의 홈 폴더(서버가 같은 Mac일 때만 알려 준다. 원격이면 `nil`이라 `~/` 입력만 받는다).
    private let homeDirectory: @MainActor () -> String?
    /// 주제를 복원했을 때(안내판을 다시 읽는다).
    var onTopicRestored: (@MainActor (ArchivedTopic) -> Void)?

    @Published private(set) var workspaceRoot = WorkspaceRootRule.fallback
    @Published private(set) var archived: [ArchivedTopic] = []
    @Published private(set) var message: String?

    init(api: any SettingsServerAPI, homeDirectory: @escaping @MainActor () -> String?) {
        self.api = api
        self.homeDirectory = homeDirectory
    }

    func load() async {
        do { workspaceRoot = try await api.workspaceRoot(); message = nil } catch { message = Self.text(error) }
        await loadArchived()
    }

    /// S23. 홈 아래인지 검사한 값만 보낸다. 저장 뒤 서버가 돌려준 값을 화면에 쓴다.
    @discardableResult
    func saveWorkspaceRoot(_ input: String) async -> Bool {
        switch WorkspaceRootRule.validate(input, home: homeDirectory()) {
        case .failure(let failure):
            message = WorkspaceRootRule.text(for: failure)
            return false
        case .success(let value):
            do {
                let saved = try await api.setWorkspaceRoot(value)
                workspaceRoot = try await api.workspaceRoot()
                message = workspaceRoot == saved ? nil : "저장했지만 서버 값이 달라요."
                return true
            } catch {
                message = Self.text(error)
                return false
            }
        }
    }

    // MARK: S24 보관한 주제

    func loadArchived() async {
        do { archived = try await api.archivedTopics() } catch { archived = []; message = Self.text(error) }
    }

    /// `POST /topics/{id}/unarchive` 뒤 목록을 다시 읽는다.
    func restore(_ topic: ArchivedTopic) async {
        do {
            try await api.unarchive(topicID: topic.id)
            message = nil
            onTopicRestored?(topic)
        } catch { message = Self.text(error) }
        await loadArchived()
    }

    private static func text(_ error: Error) -> String {
        (error as? SettingsAPIError)?.displayText ?? "서버에 요청하지 못했어요."
    }
}
