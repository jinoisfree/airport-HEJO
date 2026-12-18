import HejoCore
import SwiftUI

extension StudioWorkspaceModel {
    static let attachmentNote = "첨부는 개발실에서 지원하지 않아요."

    /// 개발 입력창 값: 공통 입력창 어댑터(composerBindings)에 권한 칩(사용자 승인·자동 허용)만 더한다.
    func accessComposerBindings(open: @escaping (StudioPickerKind) -> Void,
                                chooseAccess: @escaping () -> Void) -> ComposerBindings {
        var bindings = composerBindings(open: open)
        bindings.permission = accessLabel
        bindings.disabledReason = sendBlocker ?? photoReason(otherwise: Self.attachmentNote)
        bindings.choosePermission = accessBlocker == nil ? chooseAccess : nil
        return bindings
    }
}

/// 개발 입력창. 모양은 공통 `SharedComposer`이고 모델·추론 목록은 `StudioPickerList`를 그대로 쓴다.
/// 권한 칩은 Paseo의 권한 설정처럼 사용자 승인(기본)과 자동 허용 중에서 고른다.
struct StudioAccessComposer: View {
    let workspace: StudioWorkspaceModel
    @Local private var picker: StudioPickerKind? = nil
    @Local private var choosingAccess = false

    var body: some View {
        SharedComposer(bindings: workspace.accessComposerBindings(open: { picker = $0 }, chooseAccess: { choosingAccess = true }))
            .popover(item: $picker, arrowEdge: .top) { kind in
                StudioPickerList(workspace: workspace, kind: kind) { picker = nil }
            }
            .background {
                Color.clear.popover(isPresented: $choosingAccess, arrowEdge: .top) {
                    StudioAccessList(workspace: workspace) { choosingAccess = false }
                }
            }
    }
}

/// 권한 모드 두 가지. 고르면 새 주제는 다음 생성에, 작업은 바로 서버에 싣는다.
struct StudioAccessList: View {
    let workspace: StudioWorkspaceModel
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("권한").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(StudioWorkspaceModel.accessOptions, id: \.id) { option in
                let current = option.id == workspace.selectedAccess
                Button {
                    done()
                    Task { await workspace.chooseAccess(option.id) }
                } label: {
                    HStack {
                        Text(option.label)
                        Spacer(minLength: 12)
                        if current { Image(systemName: "checkmark") }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current ? .isSelected : [])
                .accessibilityIdentifier("studio.access." + option.id)
            }
        }
        .padding(10)
        .frame(minWidth: 200)
    }
}

/// 채팅 칸 아래(입력창 위)의 파일 범위. 제안이면 이유·파일·승인 버튼, 문제면 이유만, 확정이면 한 줄이다.
struct StudioScopeCard: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.palette) private var palette

    var body: some View {
        switch workspace.scopeDisplay {
        case .proposal(let reason, let files):
            VStack(alignment: .leading, spacing: 6) {
                Text("개발할 파일 범위를 확인해 주세요").font(.caption.bold())
                if let reason, !reason.isEmpty {
                    Text(verbatim: reason).font(.caption).foregroundStyle(palette.cardSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("studio.scope.reason")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files, id: \.self) { path in
                            Text(verbatim: path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .accessibilityIdentifier("studio.scope.files")
                HStack {
                    Spacer(minLength: 0)
                    Button("이 파일들로 개발 시작") { Task { await workspace.approveScope() } }
                        .disabled(workspace.approveBlocker != nil)
                        .help(workspace.approveBlocker ?? "이 파일들만 격리 실행에서 고쳐요")
                        .accessibilityIdentifier("studio.scope.approve")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 10))
        case .problem(let text):
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(palette.cardSubtle)
                .accessibilityIdentifier("studio.scope.problem")
        case .approved(let count):
            HStack(spacing: 6) {
                Text("개발 범위: \(count)개 파일").accessibilityIdentifier("studio.scope.approved")
                if let note = workspace.runnerNote {
                    Text(verbatim: "· " + note)
                        .foregroundStyle(workspace.runnerFailed ? Color.red : palette.dim)
                        .accessibilityIdentifier("studio.scope.runner")
                }
            }
            .font(.caption).foregroundStyle(palette.cardSubtle)
        case nil:
            EmptyView()
        }
    }
}
