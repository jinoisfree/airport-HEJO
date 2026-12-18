import SwiftUI

struct DeviceActivityBadge: View {
    let openChat: () -> Void
    private let model = DeviceActivityModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Local private var preview = false
    @Local private var dim = false

    var body: some View {
        let title = DeviceActivity.title(for: model.request?.location)
        HStack(spacing: 8) {
            Button {
                switch model.state {
                case .pending: openChat()
                case .running: preview.toggle()
                case .idle, .stopping: break
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(.yellow).frame(width: 9, height: 9)
                        .opacity(dim && !reduceMotion ? 0.35 : 1)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 0.8).repeatForever()) { dim = true }
                        }
                    Text(model.state == .pending ? "\(title) 승인 대기" :
                            model.state == .stopping ? "\(title) 중단 중" : "\(title) 사용 중")
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .popover(isPresented: $preview) {
                if model.state == .running { DeviceWorkPreview().frame(width: 320).padding(8) }
            }
            .onChange(of: model.state) { _, state in
                if state != .running { preview = false }
            }
            Button(action: model.stop) {
                Label("중단", systemImage: "stop.fill")
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(Color(red: 0.78, green: 0.12, blue: 0.16), in: Capsule())
            }
            .accessibilityLabel("\(title) 작업 중단")
            .fixedSize()
        }
        .disabled(model.state == .stopping)
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.13), in: Capsule())
    }
}
