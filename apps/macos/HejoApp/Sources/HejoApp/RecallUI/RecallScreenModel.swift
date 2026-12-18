import Foundation
import HejoCore
import SwiftUI

extension Notification.Name {
    static let recallSessionChanged = Notification.Name("hejo.recall.sessionChanged")
    static let recallPermissionChanged = Notification.Name("hejo.recall.permissionChanged")
}

typealias RecallCall = @MainActor (RecallRequest) async throws -> RecallResponse

struct RecallRegistration {
    var source = ""
    var device = ""
    var kind = "claude_app"
    var store = false
    var index = false
    var model = false
    var backup = false

    func request(revision: Int) -> RecallRequest? {
        guard store, index, ["claude_app", "claude_code", "paseo"].contains(kind),
              [source, device].allSatisfy({ value in
                  (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 95 || $0 == 45
                  }
              }) else { return nil }
        return RecallRequest(op: "configure", revision: revision, source: source, kind: kind,
                             device: device, consent: true, model: model, backup: backup)
    }
}

@MainActor
final class RecallScreenModel: ObservableObject {
    @Published private(set) var snapshot: RecallResponse?
    @Published private(set) var detail: RecallItem?
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published var query = ""
    @Published var filter = ""
    @Published var registration = RecallRegistration()
    private(set) var operation: Task<Void, Never>?

    func selectionFailed() {
        message = "파일의 출처와 형식을 확인할 수 없어요. 직접 참여한 완전한 자료를 다시 선택하세요."
    }

    func clear() {
        operation?.cancel()
        operation = nil
        snapshot = nil
        detail = nil
        query = ""
        filter = ""
        registration = RecallRegistration()
        message = nil
        busy = false
    }

    func send(_ request: RecallRequest, using call: @escaping RecallCall) {
        guard !busy else { return }
        let invalidate = ["disconnect", "forget", "restore", "configure"].contains(request.op)
        if invalidate {
            clear()
            NotificationCenter.default.post(name: .recallPermissionChanged, object: self)
        }
        run {
            let response = try await call(request)
            try Task.checkCancellation()
            self.snapshot = response
            switch request.op {
            case "read": self.detail = response.items.first { $0.id == request.id }
            case "search" where response.items.isEmpty: self.message = "일치하는 대화가 없어요."
            case "refresh": self.message = "갱신을 요청했어요. 마지막 성공 시각은 반영 후 바뀝니다."
            case "configure": self.message = "출처와 사용 범위를 저장했어요."
            case "disconnect": self.message = "연결을 해제하고 HEJO 사본을 삭제했어요."
            case "forget": self.message = "사본을 삭제하고 재수집을 차단했어요."
            case "backup": self.message = "복구 지점을 만들었어요."
            case "restore": self.message = "현재 승인과 삭제 이력을 적용해 복원했어요."
            default: break
            }
        }
    }

    func ingest(_ url: URL, source: RecallSource, revision: Int, confirmed: Bool,
                using call: @escaping RecallCall,
                load: @escaping @MainActor (URL, RecallSource, Int) async throws -> RecallRequest) {
        guard confirmed, snapshot?.revision == revision, snapshot?.sources.contains(source) == true,
              (source.kind == "claude_app" ? ["json", "zip"].contains(url.pathExtension.lowercased())
                : ["claude_code", "paseo"].contains(source.kind) && url.pathExtension.lowercased() == "jsonl")
        else { return }
        run {
            let status = try await call(RecallRequest(op: "status"))
            try Task.checkCancellation()
            guard status.storage == "ready", status.revision == revision,
                  status.sources.contains(source) else { throw CocoaError(.fileReadNoPermission) }
            let request = try await load(url, source, revision)
            try Task.checkCancellation()
            let result = try await call(request)
            try Task.checkCancellation()
            self.snapshot = result
            self.message = "가져오기를 마쳤어요. 출처별 건수와 검색 기간을 확인하세요."
        }
    }

    func export(_ source: RecallSource, revision: Int, to url: URL, using call: @escaping RecallCall) {
        guard snapshot?.revision == revision, snapshot?.sources.contains(source) == true else { return }
        run {
            var items: [RecallItem] = []
            var ids = Set<String>()
            repeat {
                let page = try await call(RecallRequest(op: "export", source: source.id, confirm: true,
                                                        offset: items.count, limit: 100))
                try Task.checkCancellation()
                guard page.revision == revision, page.sources.contains(source),
                      page.items.count <= 100,
                      page.items.allSatisfy({ $0.source == source.id && ids.insert($0.id).inserted })
                else { throw CocoaError(.fileReadCorruptFile) }
                items += page.items
                if page.items.count < 100 { break }
            } while items.count < source.count
            guard items.count == source.count else { throw CocoaError(.fileReadCorruptFile) }
            let data = try JSONEncoder().encode(items)
            try data.write(to: url, options: [.withoutOverwriting])
            self.message = "\(items.count)건을 JSON 파일로 내보냈어요."
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        detail = nil
        snapshot = nil
        operation = Task {
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                guard !Task.isCancelled else { return }
                clear()
                switch error {
                case HejoError.unauthorized, HejoError.forbidden:
                    message = "소유자 인증을 확인할 수 없어요. 다시 로그인한 뒤 상태를 확인하세요."
                case HejoError.conflict, SettingsAPIError.conflict:
                    message = "승인 범위가 바뀌었어요. 상태를 다시 확인하세요."
                default:
                    message = "처리 결과를 확인할 수 없어요. 서버 로그인과 SSD, 파일 형식과 새 저장 이름을 확인하고 상태를 다시 읽어 주세요."
                }
                return
            }
            guard !Task.isCancelled else { return }
            busy = false
            operation = nil
        }
    }
}
