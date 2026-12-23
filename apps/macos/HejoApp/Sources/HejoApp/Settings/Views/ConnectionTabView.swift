import SwiftUI

struct ConnectionTabView: View {
    @ObservedObject var model: ConnectionSettingsModel
    @SettingsLocal private var newAddress = ""
    @SettingsLocal private var addError: String?

    var body: some View {
        SettingsPage {
            SettingsCard("서버") {
                ForEach(model.servers) { server in
                    HStack {
                        Image(systemName: server.address == model.activeAddress ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(server.address == model.activeAddress ? Color.green : Color.secondary)
                            .accessibilityLabel(server.address == model.activeAddress ? "사용 중" : "미사용")
                        VStack(alignment: .leading) {
                            Text(server.title)
                            Text(server.address).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if server.address != model.activeAddress {
                            Button("사용") { Task { await model.switchTo(server.address) } }
                                .fixedSize()
                        }
                        if !server.isThisMac {
                            Button("삭제", role: .destructive) { Task { await model.removeServer(server.address) } }
                                .fixedSize()
                        }
                    }
                }
                HStack {
                    TextField("서버 주소 (예: https://example.com)", text: $newAddress)
                    Button("추가") {
                        do { try model.addServer(newAddress); newAddress = ""; addError = nil } catch {
                            addError = HejoErrorText.describe(error)
                        }
                    }
                }
                .settingsAnchor(.servers)
                if let addError { Text(addError).font(.caption).foregroundStyle(.red) }
            }
            SettingsCard("연결 상태") {
                LabeledContent("Hermes 버전", value: model.status?.hermesVersion ?? "—")
                    .settingsAnchor(.status)
                LabeledContent("계약 버전", value: model.status?.contractVersion ?? "—")
                LabeledContent("로그인 모드", value: model.status?.loginMode ?? "—")
                LabeledContent("Hermes 호환", value: model.status?.hermesCompat ?? "—")
                LabeledContent("응답 시간", value: model.latencyMilliseconds.map { "\($0)ms" } ?? "—")
                Button("새로 고침") { Task { await model.refreshStatus() } }.disabled(model.busy)
            }
            SettingsCard("작업을 맡길 컴퓨터") {
                if let notice = model.machineState.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                // 이름은 겹칠 수 있어 순서로 구분한다.
                ForEach(Array(model.machineState.machines.enumerated()), id: \.offset) { _, machine in
                    LabeledContent(machine.name, value: MachineStatusState.summary(machine))
                }
            }
            SettingsCard("로그인 및 로그아웃") {
                HStack {
                    Button("다시 로그인") { model.presentLogin() }
                    Button("로그아웃", role: .destructive) { Task { await model.logout() } }
                }
                .settingsAnchor(.login)
                Text("로그아웃하면 이 서버의 저장된 로그인 정보(키체인)를 지워요.").font(.caption).foregroundStyle(.secondary)
            }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }
        .task { await model.refreshStatus() }
        // 화면을 열 때와 사용 중 서버가 바뀔 때만 돈다.
        .task(id: model.serverGeneration) { await model.loadMachines() }
    }
}

struct AboutTabView: View {
    @ObservedObject var model: AboutModel
    var updater: AppUpdater?

    var body: some View {
        SettingsPage {
            SettingsCard("버전 및 업데이트") {
                LabeledContent("HEJO", value: model.appVersion)
                    .settingsAnchor(.version)
                LabeledContent("빌드", value: model.buildText)
                if let commit = model.commitText { LabeledContent("커밋", value: commit) }
                LabeledContent("서명", value: model.signerText)
                LabeledContent("Hermes", value: model.hermesVersion)
                LabeledContent("계약", value: model.contractVersion)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if let updater {
                        AppUpdateSection(updater: updater)
                    } else {
                        Text("업데이트 서비스가 연결되지 않아 새 버전을 확인할 수 없어요.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .settingsAnchor(.update)
            }
            SettingsCard("진단") {
                VStack(alignment: .leading) {
                    Button("로그 폴더 열기") { model.openLogFolder() }
                        .disabled(!model.canOpenLogFolder)
                        .help(model.canOpenLogFolder ? "" : AboutModel.logFolderDisabledHelp)
                    if !model.canOpenLogFolder {
                        Text(AboutModel.logFolderDisabledHelp).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .settingsAnchor(.logs)
                Button("진단 정보 복사") { model.copyDiagnostics() }
                    .settingsAnchor(.diagnostics)
                Text("주소·계정·토큰·경로는 지우고 복사해요.").font(.caption).foregroundStyle(.secondary)
                if let message = model.message { Text(message).font(.caption).foregroundStyle(.green) }
            }
        }
    }
}
