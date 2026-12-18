import AppKit
import HejoCore
import SwiftUI

/// 한 화면에서 선택한 폴더의 새 파일 한 건만 기다린다. 메일 후보는 승인 근거가 아니다.
@MainActor
struct RecallInboxView: View {
    let source: RecallSource
    let revision: Int
    let call: RecallCall
    let reload: () -> Void

    @Local private var work: Task<Void, Never>?
    @Local private var pending: RecallInbox.Candidate?
    @Local private var approved = false
    @Local private var message: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let message { Text(message).font(.caption) }
            if work == nil {
                Button("SSD에서 새 다운로드 한 건 기다리기…", action: choose)
            } else {
                HStack {
                    if let pending {
                        Text(verbatim: pending.name).lineLimit(1).truncationMode(.middle)
                        Button("참여 확인 및 전송 승인") { approved = true }
                            .disabled(approved)
                    }
                    Button("중지") { stop() }
                }
            }
        }
        .privacySensitive()
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: .recallPermissionChanged)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: .recallSessionChanged)) { _ in stop() }
    }

    private func stop() {
        work?.cancel()
        work = nil
        pending = nil
        approved = false
        message = nil
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        panel.message = "외장 SSD의 전용 수신 폴더를 선택하세요. 이 화면을 열어 둔 동안 최대 24시간 새 JSON 또는 ZIP 파일의 이름과 속성만 확인합니다."
        guard panel.runModal() == .OK, let directory = panel.url, work == nil else { return }
        let deadline = Date().addingTimeInterval(86400)
        message = "선택한 폴더에 Claude 내보내기를 저장하세요. 화면을 닫으면 대기가 끝납니다."
        work = Task { @MainActor in
            do {
                let inbox = try await Task.detached { try RecallInbox(directory: directory) }.value
                var checkAt = Date.distantPast
                while Date() < deadline {
                    try Task.checkCancellation()
                    if Date() >= checkAt {
                        let status = try await call(RecallRequest(op: "status"))
                        try Task.checkCancellation()
                        guard status.storage == "ready", status.revision == revision,
                              status.sources.contains(source) else { throw CocoaError(.fileReadNoPermission) }
                        checkAt = Date().addingTimeInterval(60)
                    }
                    if pending == nil, let file = try await inbox.poll() {
                        try Task.checkCancellation()
                        guard Date() < deadline else { break }
                        pending = file
                        message = "직접 참여한 완전한 대화만 있는지 확인하세요. 자동화 전용·혼합·불명 자료는 승인하지 마세요. 승인하면 서버 SSD에 사본과 검색 색인을 만듭니다."
                        NSApp.requestUserAttention(.informationalRequest)
                    }
                    if approved, let file = pending {
                        pending = nil
                        message = "승인과 파일 변경 여부를 확인하고 있어요."
                        _ = try await RecallExportIntake.transfer(source: source, revision: revision,
                            expires: deadline, participationConfirmed: approved, call: call) {
                                try await inbox.read(file)
                            }
                        try Task.checkCancellation()
                        stop()
                        message = "반영을 마쳤어요. 내려받은 원본은 그대로 남아 있어요."
                        reload()
                        return
                    }
                    try await Task.sleep(for: .seconds(2))
                }
                stop()
                message = "24시간이 지나 대기를 끝냈어요."
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                message = "수신을 중단했어요. 연결과 SSD를 확인하고 ‘새 내보내기 선택’으로 다시 시도하세요."
            }
        }
    }
}
