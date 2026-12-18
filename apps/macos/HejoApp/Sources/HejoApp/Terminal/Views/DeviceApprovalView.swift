import HejoCore
import SwiftUI

struct DeviceApprovalView: View {
    @Environment(\.palette) private var palette
    private let device = DeviceActivityModel.shared

    var body: some View {
        if device.state == .pending, let request = device.request {
            VStack(alignment: .leading, spacing: 8) {
                Text("CLEARANCE REQUEST · \(request.profile)")
                    .font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.ticketNumber)
                Text("\(DeviceActivity.title(for: request.location)) · \(Self.operation(request.op))")
                    .font(.system(size: 13, weight: .bold))
                ScrollView {
                    Text(verbatim: Self.details(request, folder: device.folder))
                        .font(.mono(12)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 104).padding(8)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                if device.replacesExistingFile {
                    Text("기존 내용을 모두 교체합니다. 파일 권한은 소유자 읽기·쓰기로 바뀌며 확장 속성은 유지되지 않아요.").foregroundStyle(TerminalPalette.error).bold()
                }
                if request.op == "type" { Text("입력란의 현재 내용을 모두 교체합니다.").bold() }
                if request.location == "isolated" {
                    Text("서버의 같은 로그인 세션에서 이 전달 전용 웹 창을 사용해요. 미리보기를 열면 이 창의 웹 화면만 이 Mac으로 보내요.")
                } else if request.location == "desktop" {
                    Text("HEJO에 손쉬운 사용 권한이 필요해요. 승인 후 10초 안에 대상 창으로 전환하고 1초간 마우스와 키보드 입력을 멈춰 주세요.")
                }
                Text("작업 결과를 직원에게 보냅니다. 개인정보나 비밀이 포함될 수 있으니 대상을 확인하세요.")
                    .foregroundStyle(.secondary)
                actions(request)
            }
            .id(request.id)
            .font(.system(size: 12)).foregroundStyle(palette.cardInk)
            .padding(12)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0xF2A900), lineWidth: 1.5))
            .bubbleWidth(.card)
        }
    }

    private func actions(_ request: DeviceRequest) -> some View {
        let scopes = Self.scopes(request, replaces: device.replacesExistingFile)
        return HStack(spacing: 8) {
            Button(Self.title(.deny)) { decide(.deny, request) }.foregroundStyle(TerminalPalette.error)
            Button(Self.title(.once)) { decide(.once, request) }
                .buttonStyle(.borderedProminent).tint(Color(hex: 0xF2A900))
                .foregroundStyle(TerminalPalette.amberInk)
            if !scopes.isEmpty {
                Menu("범위 허락") {
                    ForEach(scopes, id: \.rawValue) { scope in
                        Button(Self.title(scope)) { decide(scope, request) }
                    }
                }.fixedSize()
            }
        }
    }

    private func decide(_ decision: DeviceDecision, _ request: DeviceRequest) {
        guard device.request == request else { return }
        device.decide(decision)
    }

    static func scopes(_ request: DeviceRequest, replaces: Bool) -> [DeviceDecision] {
        guard request.location == "local", !replaces else { return [] }
        switch request.op {
        case "read": return [.session, .topic, .folder, .employee]
        case "write", "command": return [.session, .topic, .employee]
        default: return []
        }
    }

    private static func title(_ decision: DeviceDecision) -> String {
        switch decision {
        case .deny: "거절"
        case .once: "한 번 허락"
        case .session: "이번 전달에서 같은 작업"
        case .topic: "이 주제에서 같은 작업"
        case .folder: "이 파일과 같은 폴더의 모든 파일 읽기"
        case .employee: "이 직원의 모든 주제에서 같은 작업"
        }
    }

    private static func operation(_ op: String) -> String {
        switch op {
        case "command": "명령 실행"
        case "read": "파일 읽기"
        case "write": "파일 쓰기"
        case "observe": "화면 요소 조회"
        case "click": "화면 버튼 누르기"
        case "type": "화면에 글 입력"
        default: op
        }
    }

    static func details(_ request: DeviceRequest, folder: URL?) -> String {
        var lines = ["주제 \(request.topicID.debugDescription)", "\(DeviceActivity.title(for: request.location)) · \(request.op)"]
        if let folder, request.payload["path"] != nil {
            lines.append("작업 폴더 \(folder.path.debugDescription)")
        }
        for (key, value) in request.payload.sorted(by: { $0.key < $1.key }) {
            lines.append("\(key) = \(value.debugDescription)")
        }
        return lines.joined(separator: "\n")
    }
}
