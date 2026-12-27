import AppKit
import HejoCore
import SwiftUI
import UniformTypeIdentifiers

struct RecallView: View {
    let call: RecallCall
    var openSettings: (() -> Void)?
    @StateObject private var screen = RecallScreenModel()
    @Local private var prompt: Approval?

    private struct Approval: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let action: String
        var destructive = false
        let proceed: @MainActor () -> Void
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("연결 상태 다시 읽기") { reload() }
                if let openSettings { Button("관제실에서 연결", action: openSettings) }
                if screen.busy { ProgressView().controlSize(.small) }
            }
            if let message = screen.message {
                Text(verbatim: message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("recall.notice")
            }
            if let state = screen.snapshot {
                if openSettings == nil, let backup = state.dataBackup {
                    Text(verbatim: "HEJO 자료 · 마지막 SSD 백업 \(backup.day ?? "없음") · iCloud \(backup.cloud ?? "없음")")
                    if let trouble = backup.trouble { Text(verbatim: trouble).foregroundStyle(.orange) }
                    Divider()
                }
                if state.storage == "ready" {
                    if state.sources.isEmpty {
                        Text("연결한 외부 자료가 없어요").foregroundStyle(.secondary)
                    } else {
                        if openSettings != nil { search(state) }
                        ForEach(state.sources) { source in
                            Divider()
                            sourceRow(source, revision: state.revision)
                        }
                    }
                    if openSettings == nil {
                        Divider()
                        registration(state)
                        recovery(state)
                    }
                } else {
                    Text(state.storage == "unconfigured"
                         ? "연결한 외부 자료가 없어요. 서버에서 전용 SSD를 먼저 설정하세요."
                         : "전용 SSD를 확인할 수 없어 대화 기억을 중단했어요.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(screen.busy)
        .privacySensitive()
        .accessibilityIdentifier("recall.workspace")
        .alert(item: $prompt) { approval in
            let accept: Alert.Button = approval.destructive
                ? .destructive(Text(approval.action), action: approval.proceed)
                : .default(Text(approval.action), action: approval.proceed)
            return Alert(title: Text(approval.title), message: Text(approval.detail),
                         primaryButton: accept, secondaryButton: .cancel(Text("취소")))
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .recallSessionChanged)) { _ in
            prompt = nil
            screen.clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: .recallPermissionChanged)) { event in
            if event.object as? RecallScreenModel !== screen {
                prompt = nil
                screen.clear()
            }
        }
        .onDisappear { prompt = nil; screen.clear() }
    }

    private func reload() {
        screen.send(RecallRequest(op: "status"), using: call)
    }

    private func registration(_ state: RecallResponse) -> some View {
        let draft = screen.registration
        let existing = state.sources.first { $0.id == draft.source }
        return DisclosureGroup("출처 등록 또는 사용 범위 변경") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("종류", selection: $screen.registration.kind) {
                    Text("Claude 앱").tag("claude_app")
                    Text("Claude Code 직접 대화").tag("claude_code")
                    Text("Paseo 사용자 참여 대화").tag("paseo")
                }
                TextField("출처 별칭", text: $screen.registration.source)
                TextField("기기 별칭", text: $screen.registration.device)
                Text("영문·숫자·밑줄·하이픈 1~64자. 경로나 계정 정보는 입력하지 마세요.").font(.caption)
                if let existing {
                    Text("등록된 \(existing.id)의 범위를 변경합니다. 기기와 종류를 바꾸려면 먼저 해제하세요.")
                }
                Text("파일당 최대 32 MiB입니다. 사본과 검색용 정보는 삭제 또는 해제할 때까지 남습니다. 백업은 별도 보관하며 복원 시 삭제 이력을 적용합니다. 모델 사용을 켜면 관련 발췌와 요청한 상세가 헤드의 모델 제공자에게 전송될 수 있어요. 이미 보낸 답변과 모델 세션은 해제해도 남습니다.")
                    .font(.callout)
                Toggle("서버 전용 SSD에 대화 사본 보관", isOn: $screen.registration.store)
                Toggle("서버에서 대화 본문 검색 및 출처·날짜 색인 생성", isOn: $screen.registration.index)
                Toggle("현재 헤드의 모델에 검색한 내용 전송 허용", isOn: $screen.registration.model)
                Toggle("서버 SSD 복구 지점에 포함", isOn: $screen.registration.backup)
                Button("동의하고 저장") {
                    if let request = draft.request(revision: state.revision) {
                        screen.send(request, using: call)
                    }
                }
                .disabled(draft.request(revision: state.revision) == nil ||
                          existing.map { $0.kind != draft.kind || $0.device != draft.device } == true)
            }
            .onChange(of: [draft.kind, draft.source, draft.device]) { _, _ in
                screen.registration.store = false
                screen.registration.index = false
                screen.registration.model = false
                screen.registration.backup = false
            }
        }
    }

    private func sourceRow(_ source: RecallSource, revision: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(source.id) · \(source.kind) · \(source.device)").font(.headline)
            Text("\(Self.label(source.state)) · 출처 전체 \(source.count)건 · 헤드 모델 \(source.model ? "허용" : "꺼짐") · 백업 \(source.backup ? "허용" : "꺼짐")")
            Text("검색 가능 \(source.first ?? "미확인") ~ \(source.last ?? "미확인")")
            Text("마지막 반영 \(source.lastSuccess ?? "없음") · 이후 자료와 기간 내 누락 여부는 미확인")
                .foregroundStyle(.secondary)
            if source.kind == "claude_app" {
                Text("자료나 링크가 만료되면 Claude에서 로그인 후 새 내보내기를 내려받으세요.").font(.caption)
                if openSettings == nil && source.state != "blocked" {
                    RecallInboxView(source: source, revision: revision, call: call) { result in
                        try screen.acceptImport(result, source: source)
                    }
                    .id("\(source.id):\(revision)")
                }
            }
            HStack {
                Button("지금 갱신") {
                    screen.send(RecallRequest(op: "refresh", revision: revision, source: source.id), using: call)
                }
                if openSettings == nil {
                    Button(source.kind == "claude_app" ? "새 내보내기 선택…" : "참여 세션 선택…") {
                        chooseFile(source, revision: revision)
                    }
                    Button("반출…") {
                        prompt = Approval(title: "\(source.id) 사본을 내보낼까요?",
                                          detail: "자료 \(source.count)건을 암호화하지 않은 JSON으로 저장합니다. 개인 위치에 새 이름으로 저장하세요. 해제해도 이 파일은 남습니다.",
                                          action: "저장 위치 선택") {
                            let panel = NSSavePanel()
                            panel.allowedContentTypes = [.json]
                            panel.nameFieldStringValue = "conversations.json"
                            if panel.runModal() == .OK, let url = panel.url {
                                screen.export(source, revision: revision, to: url, using: call)
                            }
                        }
                    }.disabled(source.count == 0)
                    Button("연결 해제…", role: .destructive) {
                        prompt = Approval(title: "\(source.id) 연결을 해제할까요?",
                                          detail: "갱신과 헤드 참고를 중단하고 HEJO 사본과 색인을 삭제합니다. 외부 원본과 기존 백업은 남지만 복원 시 해제 이력을 적용합니다.",
                                          action: "해제하고 삭제", destructive: true) {
                            screen.send(RecallRequest(op: "disconnect", revision: revision,
                                                      source: source.id, confirm: true), using: call)
                        }
                    }
                }
            }
        }
        .font(.callout)
        .accessibilityIdentifier("recall.source")
    }

    private static func label(_ state: String) -> String {
        switch state {
        case "waiting": "자료 대기"
        case "pending": "갱신 대기"
        case "ready": "반영됨"
        default: "연결 확인 필요"
        }
    }

    private func chooseFile(_ source: RecallSource, revision: Int) {
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = source.kind == "claude_app"
            ? [.json, .zip] : [UTType(filenameExtension: "jsonl") ?? .data]
        panel.message = "직접 참여한 완전한 대화만 선택하세요. 자동화 전용·혼합·출처 불명 자료는 제외하세요."
        guard panel.runModal() == .OK, let url = panel.url, screen.snapshot?.revision == revision else { return }
        let file: RecallIntake.Selection
        do {
            file = try RecallIntake.Selection(url: url, source: source)
        } catch {
            screen.selectionFailed()
            return
        }
        prompt = Approval(title: "내가 참여한 \(source.kind) 대화만 담겼나요?",
                          detail: "\(url.lastPathComponent)\n\(source.id) · \(source.device)\n자동화 전용·혼합·불명·누락이 없음을 본문 밖의 정보로 확인한 경우에만 승인하세요. 파일 전체를 읽어 서버로 보내고 사본과 색인을 만듭니다.",
                          action: "참여 확인 및 전송 승인") {
            screen.ingest(url, source: source, revision: revision, confirmed: true, using: call) { _, _, revision in
                try await file.load(revision: revision)
            }
        }
    }

    private func recovery(_ state: RecallResponse) -> some View {
        DisclosureGroup("SSD 백업과 복원 · 복구 지점 \(state.backups.count)개") {
            VStack(alignment: .leading) {
                Button("백업 만들기…") {
                    let ids = state.sources.filter(\.backup).map(\.id).joined(separator: ", ")
                    prompt = Approval(title: "SSD에 복구 지점을 만들까요?",
                                      detail: "허용한 출처 \(ids)의 사본을 별도로 보관합니다.", action: "백업") {
                        screen.send(RecallRequest(op: "backup", revision: state.revision, confirm: true), using: call)
                    }
                }.disabled(!state.sources.contains(where: \.backup))
                ForEach(state.backups, id: \.self) { name in
                    Button("복원…  \(name)") {
                        prompt = Approval(title: "선택한 시점으로 복원할까요?",
                                          detail: "\(name)\n현재 자료가 바뀌며 이후 변경이 사라질 수 있습니다. 복구본을 검사하고 현재 승인과 삭제 이력을 우선합니다.",
                                          action: "복원", destructive: true) {
                            screen.send(RecallRequest(op: "restore", revision: state.revision,
                                                      name: name, confirm: true), using: call)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func search(_ state: RecallResponse) -> some View {
        let request = screen.searchRequest
        HStack {
            Picker("출처", selection: $screen.filter) {
                Text("전체").tag("")
                ForEach(state.sources) { source in Text(source.id).tag(source.id) }
            }.fixedSize()
            TextField("승인한 대화 검색", text: $screen.query)
                .autocorrectionDisabled()
                .onSubmit { searchFor(request) }
            Button("검색") { searchFor(request) }.disabled(request == nil)
        }
        if let item = screen.detail {
            Text(verbatim: "\(item.source) · \(item.role) · \(item.at.isEmpty ? "시각 미확인" : item.at)")
            Text(verbatim: "대화 \(item.conversation) · 분기 \(item.branch)").font(.caption)
            Text(verbatim: item.text).textSelection(.enabled)
            HStack {
                Button("다시 검색") { searchFor(request) }.disabled(request == nil)
                Button("HEJO 사본 삭제…", role: .destructive) {
                    prompt = Approval(title: "\(item.source)의 이 메시지를 지울까요?",
                                      detail: "원본은 유지합니다. 사본을 삭제하고 재수집과 백업에서의 복원을 차단합니다.",
                                      action: "삭제", destructive: true) {
                        screen.send(RecallRequest(op: "forget", revision: state.revision, id: item.id,
                                                  confirm: true), using: call)
                    }
                }
            }
        } else {
            ForEach(state.items) { item in
                Button {
                    screen.send(RecallRequest(op: "read", id: item.id), using: call)
                } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: "\(item.source) · \(item.role) · \(item.at.isEmpty ? "시각 미확인" : item.at)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: item.text).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }
    }

    private func searchFor(_ request: RecallRequest?) {
        if let request { screen.send(request, using: call) }
    }
}
