import AppKit
import SwiftUI

struct DeviceAccessSettings: View {
    let profile: String
    private let device = DeviceActivityModel.shared

    var body: some View {
        let enabled = device.profiles.contains(profile)
        VStack(alignment: .leading, spacing: 10) {
            Toggle("내 Mac 접근", isOn: Binding(
                get: { enabled },
                set: { device.setEnabled($0, profile: profile) }))
                .toggleStyle(.switch).disabled(!device.connected)
            Text("이 직원이 서버 전용 창이나 내 Mac의 파일·명령·화면 조작을 요청할 수 있어요. 위 승인 모드와 별도로 허락을 받고, 끄면 이 직원의 허락이 사라져요.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            if enabled {
                controls
            }
            if let notice = device.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            let count = device.grantCount(profile)
            Text("이 직원의 허락 \(count)건")
            Button("모두 철회") { device.revoke(profile) }.disabled(count == 0)
        }
        Picker("작업 공간", selection: Binding(get: { device.workspace }, set: { device.setWorkspace($0) })) {
            Text("자동").tag("auto")
            Text("서버 전용 창만").tag("isolated")
            Text("내 데스크톱").tag("desktop")
        }
        Text("자동과 전용 창은 서버의 같은 로그인 세션에서 등록된 웹 작업만 열어요. 지원되지 않으면 화면 작업을 거절해요. 실제 화면을 쓰려면 내 데스크톱을 선택한 뒤 새로 보내고 매번 승인하세요.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("작업 폴더 선택…", action: chooseFolder)
            Text(device.folder?.path ?? "선택 안 함").lineLimit(1).truncationMode(.middle)
                .help(device.folder?.path ?? "")
        }
        Text("작업 공간과 폴더는 이 서버의 모든 직원에게 적용돼요. 폴더를 바꾸면 모두의 허락이 사라져요.")
            .font(.caption).foregroundStyle(.secondary)
        Text("공유 라이브러리의 툴셋에서 hejo_device를 켜 주세요.").font(.caption)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = device.folder
        panel.prompt = "작업 폴더로 선택"
        panel.message = "이 서버에 연결된 직원 모두의 기존 허락을 철회하고 작업 폴더를 지정합니다."
        if panel.runModal() == .OK, let url = panel.url, device.profiles.contains(profile) {
            device.selectFolder(url)
        }
    }
}
