import AppKit
import Combine
import HejoCore
import SwiftUI
import UniformTypeIdentifiers

/// 사용자가 본문 외부의 실행 기록과 대조한 개별 세션 한 판본에 한해 다음 요청을 처리한다.
struct RecallSessionApproval: Sendable {
    let file: RecallIntake.Selection
    let revision: Int
    let sessionID: String

    init?(file: RecallIntake.Selection, revision: Int, sessionID: String,
          creation: String, resumesAndBranches: String, participated: Bool) {
        let id = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard participated, !id.isEmpty, revision >= 0, ["claude_code", "paseo"].contains(file.source.kind),
              creation == file.source.kind, resumesAndBranches == creation else { return nil }
        self.file = file
        self.revision = revision
        self.sessionID = id
    }

    func pending(in state: RecallResponse) throws -> Bool {
        let saved = file.source
        let matches = state.sources.filter { $0.id == saved.id }
        guard state.storage == "ready", state.revision == revision,
              matches.count == 1, let current = matches.first,
              current.device == saved.device, current.kind == saved.kind, current.model == saved.model,
              current.backup == saved.backup, current.lastSuccess == saved.lastSuccess,
              current.count == saved.count, current.first == saved.first, current.last == saved.last,
              ["waiting", "pending", "ready"].contains(current.state)
        else { throw CocoaError(.fileReadNoPermission) }
        return current.state == "pending"
    }
}

@MainActor
final class RecallDevice: ObservableObject {
    static let shared = RecallDevice()
    @Published private(set) var state: RecallResponse?
    @Published private(set) var notice: String?
    @Published private(set) var active: String?
    private(set) var operation: Task<Void, Never>?
    private var changes: AnyCancellable?
    private let pollInterval: Duration

    init(center: NotificationCenter = .default, pollInterval: Duration = .seconds(60)) {
        self.pollInterval = pollInterval
        changes = center.publisher(for: .recallSessionChanged)
            .merge(with: center.publisher(for: .recallPermissionChanged))
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
    }

    func stop() {
        operation?.cancel()
        operation = nil
        active = nil
        notice = nil
        state = nil
    }

    func load(using call: @escaping RecallCall) {
        stop()
        operation = Task {
            do {
                let result = try await call(RecallRequest(op: "status"))
                try Task.checkCancellation()
                guard result.storage == "ready" else { throw CocoaError(.fileReadNoPermission) }
                state = result
                if !result.sources.contains(where: { Self.eligible($0) }) {
                    notice = "먼저 이 Mac의 Claude Code 또는 Paseo 출처를 등록하세요."
                }
            } catch {
                guard !Task.isCancelled else { return }
                notice = "기기 등록 상태를 확인하지 못했어요."
            }
            operation = nil
        }
    }

    static func eligible(_ source: RecallSource) -> Bool {
        ["claude_code", "paseo"].contains(source.kind) && ["waiting", "ready", "pending"].contains(source.state)
    }

    private static func transient(_ failure: ConnectionFailure) -> Bool {
        switch failure {
        case .timeout, .refused: return true
        case .other(let code):
            return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                    NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed].contains(code)
        }
    }

    // 연결이 끊기면 읽은 본문을 버리고 다음 조회에서 승인과 판본을 처음부터 확인한다.
    private func prepare(_ approval: RecallSessionApproval, using call: RecallCall) async throws -> RecallRequest? {
        do {
            let status = try await call(RecallRequest(op: "status"))
            try Task.checkCancellation()
            notice = nil
            guard try approval.pending(in: status) else { return nil }
            let request = try await approval.file.load(revision: status.revision, sessionID: approval.sessionID)
            try Task.checkCancellation()
            let current = try await call(RecallRequest(op: "status"))
            try Task.checkCancellation()
            guard try approval.pending(in: current) else { throw CocoaError(.fileReadNoPermission) }
            return request
        } catch HejoError.connectionFailed(let failure) where Self.transient(failure) {
            try Task.checkCancellation()
            notice = "연결이 끊겼어요. 매분 연결을 확인하고 권한과 파일 판본을 다시 검사해요."
            return nil
        }
    }

    func authorize(_ approval: RecallSessionApproval, using call: @escaping RecallCall) {
        guard let state, state.revision == approval.revision, state.sources.contains(approval.file.source),
              active == nil else { return }
        stop()
        active = approval.file.source.id
        operation = Task {
            do {
                while true {
                    try Task.checkCancellation()
                    if let request = try await prepare(approval, using: call) {
                        try Task.checkCancellation()
                        try approval.file.verifyVersion()
                        // 서버가 이미 반영했을 수 있는 전송은 자동으로 반복하지 않는다.
                        _ = try await call(request)
                        try Task.checkCancellation()
                        notice = "승인한 세션을 전송했어요. 다음 판본은 다시 확인해 주세요."
                        break
                    }
                    try await Task.sleep(for: pollInterval)
                }
            } catch {
                guard !Task.isCancelled else { return }
                notice = "갱신을 중단했어요. 연결과 권한, 세션 판본을 확인하고 다시 승인하세요."
            }
            active = nil
            operation = nil
        }
    }
}

struct RecallDeviceView: View {
    let model: ControlRoomSettingsModel
    @ObservedObject private var device = RecallDevice.shared
    @Local private var file: RecallIntake.Selection?
    @Local private var sessionID = ""
    @Local private var creation = ""
    @Local private var resumed = ""
    @Local private var participated = false
    @Local private var denied = false

    var body: some View {
        DisclosureGroup("이 Mac에서 다음 갱신에 참여") {
            VStack(alignment: .leading, spacing: 8) {
                if let active = device.active {
                    Text("\(active) · 다음 갱신 요청 대기 중")
                    Button("전송 승인 취소") { device.stop() }
                } else {
                    Button("등록 기기와 출처 확인") { reset(); device.load(using: model.recall) }
                    if let state = device.state {
                        ForEach(state.sources.filter { RecallDevice.eligible($0) }) { source in
                            Button("\(source.device) · \(source.id) · \(source.kind) 세션 선택…") {
                                choose(source)
                            }
                        }
                        if let file, state.sources.contains(file.source) {
                            Text(verbatim: "\(file.source.device) · \(file.source.id) · \(file.url.lastPathComponent)")
                            Text("본문 밖의 실행 기록에서 생성·재개·분기 전체를 확인하세요. 자동화 전용·혼합·불명 자료는 허용되지 않아요.")
                            TextField("외부 실행 기록의 세션 ID", text: $sessionID)
                            origin("생성", value: $creation)
                            origin("재개·분기 포함 전체", value: $resumed)
                            Toggle("이 Mac에서 내가 직접 참여한 완전한 단일 세션임을 확인했어요.", isOn: $participated)
                            Text("앱을 종료하거나 승인을 취소할 때까지 매분 요청을 확인합니다. 현재 판본 전체를 한 번만 서버로 보내 사본과 검색 색인을 만듭니다. 파일 변경 시 새 승인이 필요합니다.")
                            let approval = RecallSessionApproval(file: file, revision: state.revision,
                                sessionID: sessionID, creation: creation, resumesAndBranches: resumed,
                                participated: participated)
                            Button("다음 갱신에 한 번 전송 허용") {
                                if let approval {
                                    device.authorize(approval, using: model.recall)
                                    reset()
                                }
                            }.disabled(approval == nil)
                        }
                    }
                    if denied { Text("링크가 아닌 32 MiB 이하의 내 JSONL 파일을 선택하세요.") }
                }
                if let notice = device.notice { Text(notice) }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .privacySensitive()
        .onReceive(NotificationCenter.default.publisher(for: .recallSessionChanged)) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: .recallPermissionChanged)) { _ in reset() }
        .onDisappear { reset(); if device.active == nil { device.stop() } }
    }

    private func origin(_ label: String, value: Binding<String>) -> some View {
        Picker(label, selection: value) {
            Text("미확인·혼합·자동화").tag("")
            Text("Claude Code 직접 대화").tag("claude_code")
            Text("Paseo 참여 대화").tag("paseo")
        }
    }

    private func choose(_ source: RecallSource) {
        reset()
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url, device.state?.sources.contains(source) == true
        else { return }
        file = try? RecallIntake.Selection(url: url, source: source)
        denied = file == nil
    }

    private func reset() {
        file = nil
        sessionID = ""
        creation = ""
        resumed = ""
        participated = false
        denied = false
    }
}
