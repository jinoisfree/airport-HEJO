import HejoCore
import SwiftUI

struct ClaudeMemorySettingsView: View {
    @ObservedObject var model: ControlRoomSettingsModel
    @SettingsLocal private var root = ""

    static func stateLabel(_ state: String) -> String {
        switch state {
        case "ok": "연결됨"
        case "missing": "폴더 없음"
        default: "읽을 수 없음"
        }
    }

    var body: some View {
        SettingsCard("클로드 기억") {
            Text("Hermes가 도는 컴퓨터의 Claude Code 기억 폴더를 읽기만 합니다.")
                .font(.callout)
            if let settings = model.claudeSettings {
                ForEach(settings.folders) { folder in
                    HStack {
                        folderInfo(folder.label, path: folder.path, count: folder.count)
                        Text(Self.stateLabel(folder.state))
                            .font(.caption)
                            .foregroundStyle(folder.state == "ok" ? Color.secondary : Color.orange)
                        Toggle(folder.label, isOn: Binding(
                            get: { folder.enabled },
                            set: { on in Task { await model.changeClaudeMemory(.toggle(folder, on)) } }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        Button("빼기") { Task { await model.changeClaudeMemory(.remove(folder)) } }
                    }
                }
                if settings.folders.isEmpty {
                    Text("연결한 기억 폴더가 없어요.").foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    TextField("서버의 Claude 홈 또는 기억 폴더 절대 경로", text: $root)
                        .autocorrectionDisabled()
                    Button("찾기") { Task { await model.discoverClaudeMemory(root: root) } }
                        .disabled(root.isEmpty)
                }
                let limit = ControlRoomSettingsModel.claudeFolderLimit
                if settings.folders.count >= limit {
                    Text("기억 폴더는 최대 \(limit)개까지 연결할 수 있어요.").font(.caption)
                }
                ForEach(model.claudeCandidates, id: \.path) { candidate in
                    HStack {
                        folderInfo(candidate.label, path: candidate.path, count: candidate.count)
                        Button("추가") { Task { await model.changeClaudeMemory(.add(candidate)) } }
                            .disabled(settings.folders.count >= limit)
                    }
                }
            }
            if let message = model.claudeMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("새로고침") { Task { await model.loadClaudeMemory() } }
                if model.claudeBusy { ProgressView().controlSize(.small) }
            }
        }
        .accessibilityIdentifier("settings.controlRoom.claudeMemory")
        .disabled(model.claudeBusy)
        .task { await model.loadClaudeMemory() }
        .onDisappear {
            root = ""
            model.clearClaudeMemory()
        }
    }

    private func folderInfo(_ label: String, path: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) · \(count)건")
            Text(path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(path)
    }
}
