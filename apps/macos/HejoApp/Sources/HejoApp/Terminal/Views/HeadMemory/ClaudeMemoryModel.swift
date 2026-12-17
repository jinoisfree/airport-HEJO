import Foundation
import HejoCore
import Observation

// 화면이 열린 동안에만 이름과 조회 결과를 보관한다. 폴더 경로와 후보는 남기지 않는다.
@MainActor @Observable
final class ClaudeMemoryModel {
    @ObservationIgnored private let service: any HeadMemoryService
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var selection = 0
    @ObservationIgnored private var query: String?
    private(set) var labels: [String: String] = [:]
    private(set) var items: [ClaudeMemoryItem] = []
    private(set) var nextCursor: String?
    private(set) var selectedID: String?
    private(set) var detail: ClaudeMemoryItem?
    private(set) var loading = false
    private(set) var detailLoading = false
    private(set) var error: String?

    init(service: any HeadMemoryService) {
        self.service = service
    }

    static func typeLabel(_ type: String) -> String {
        switch type {
        case "user": "사용자"
        case "feedback": "작업 방식"
        case "project": "프로젝트"
        case "reference": "참고"
        default: "기타"
        }
    }

    func clear() {
        generation += 1
        selection += 1
        labels = [:]
        items = []
        selectedID = nil
        detail = nil
        nextCursor = nil
        query = nil
        loading = false
        detailLoading = false
        error = nil
    }

    func reload(_ search: String = "") async {
        clear()
        let token = generation
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        query = text.isEmpty ? nil : text
        loading = true
        do {
            let settings = try await service.claudeMemorySettings()
            guard generation == token else { return }
            for folder in settings.folders where folder.enabled {
                labels[folder.id] = folder.label
            }
            guard !labels.isEmpty else {
                loading = false
                return
            }
            await loadPage(cursor: nil)
        } catch {
            guard generation == token else { return }
            self.error = "클로드 기억 연결을 확인하지 못했어요."
            loading = false
        }
    }

    func loadMore() async {
        guard !loading, let nextCursor else { return }
        await loadPage(cursor: nextCursor)
    }

    private func loadPage(cursor: String?) async {
        let token = generation
        loading = true
        error = nil
        defer { if generation == token { loading = false } }
        do {
            let page = try await service.claudeMemoryItems(
                folderID: nil, query: query, limit: HeadMemoryModel.pageSize, cursor: cursor)
            guard generation == token else { return }
            // 위치 기반 쪽 사이에 파일이 바뀌면 같은 항목이 다시 올 수 있다.
            var known = Set(items.map(\.id))
            for item in page.items where labels[item.folderID] != nil && known.insert(item.id).inserted {
                items.append(item)
            }
            nextCursor = page.nextCursor
        } catch {
            guard generation == token else { return }
            self.error = "클로드 기억 목록을 읽지 못했어요."
        }
    }

    func select(_ id: String) async {
        guard let row = items.first(where: { $0.id == id }) else { return }
        selection += 1
        let token = selection
        selectedID = id
        detail = nil
        error = nil
        detailLoading = true
        defer { if selection == token { detailLoading = false } }
        do {
            let item = try await service.claudeMemoryItem(id: id)
            guard selection == token, item.id == id, row.folderID == item.folderID else { return }
            detail = item
        } catch {
            guard selection == token else { return }
            if HeadMemoryModel.code(of: error) == "not_found" {
                await reload(query ?? "")
            } else {
                self.error = "클로드 기억 본문을 읽지 못했어요."
            }
        }
    }
}
