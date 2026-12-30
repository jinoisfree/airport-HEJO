import AppKit
import HejoCore
import SwiftUI

/// 오른쪽 카드: 대화, 판 기록, 정보(시안의 `.chat`).
struct ArtifactViewerSide<Chat: View>: View {
    @Environment(\.palette) private var palette
    let detail: ArtifactDetail
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let session: ArtifactViewerSession
    let isShown: Bool
    /// 좁은 창에서 결과물로 돌아가는 길.
    let backToStage: (() -> Void)?
    @ViewBuilder let chat: () -> Chat

    var body: some View {
        VStack(spacing: 0) {
            tabs
            ZStack {
                conversation
                switch state.side {
                case .chat: EmptyView()
                case .versions: ArtifactVersionsPane(detail: detail, model: model, state: state, session: session)
                case .info: ArtifactInfoPane(detail: detail, model: model, state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder, lineWidth: 1))
        .background { RoundedRectangle(cornerRadius: 16).fill(palette.cardBackground).shadow(color: .black.opacity(0.22), radius: 22, y: 18) }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            tab(.chat, "대화")
            tab(.versions, "판 기록 \(detail.artifact.version)")
            tab(.info, "정보")
            Spacer(minLength: 0)
            if let backToStage {
                ArtifactViewerAct(title: "결과물 보기", identifier: "artifact.side.back", weight: .semibold, action: backToStage)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private func tab(_ side: ArtifactScreenState.Side, _ title: String) -> some View {
        let isOn = state.side == side
        return Button { state.side = side } label: {
            Text(title).fontWeight(isOn ? .semibold : .regular).foregroundStyle(isOn ? palette.cardInk : palette.cardSubtle)
                .lineLimit(1).padding(.horizontal, 12).frame(height: 32)
                .background(isOn ? palette.agentBubble : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.hejo)
        .fixedSize()
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("artifact.side.\(side.rawValue)")
    }

    @ViewBuilder private var conversation: some View {
        let isActive = state.side == .chat
        if detail.artifact.topicID == nil || detail.reviseBlock == .topicDeleted {
            if isActive {
                ArtifactViewerMessage(
                    symbol: "bubble.left.and.exclamationmark.bubble.right", title: "이 대화는 지워졌어요",
                    detail: "결과물은 남아 있지만 직원에게 고쳐 달라고 할 수는 없어요.")
            }
        } else {
            chat()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ArtifactHiddenFocus(isHidden: !isActive || !isShown))
                // 채팅 카드의 그림자가 탭 위로 번지지 않게 한다.
                .clipped()
                .artifactShown(isActive)
        }
    }
}

/// 대화를 숨길 때 그 입력칸에 커서가 남아 있으면 뺀다(보이지 않는 입력창에 글이 들어가지 않게).
private struct ArtifactHiddenFocus: NSViewRepresentable {
    let isHidden: Bool

    final class Coordinator { var wasHidden = true }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        defer { context.coordinator.wasHidden = isHidden }
        guard isHidden, !context.coordinator.wasHidden, let window = view.window, let focused = window.firstResponder as? NSView else { return }
        let area = view.convert(view.bounds, to: nil)
        let place = focused.convert(focused.visibleRect, to: nil)
        guard area.contains(NSPoint(x: place.midX, y: place.midY)) else { return }
        // 화면을 고치는 도중에 초점을 바꾸면 SwiftUI가 다시 불리므로 다음 차례로 미룬다.
        DispatchQueue.main.async { [weak window, weak focused] in
            if let window, let focused, window.firstResponder === focused { window.makeFirstResponder(nil) }
        }
    }
}

// MARK: 판 기록

private struct ArtifactVersionsPane: View {
    @Environment(\.palette) private var palette
    let detail: ArtifactDetail
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let session: ArtifactViewerSession

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(detail.versions, id: \.version) { row($0) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func row(_ version: ArtifactVersion) -> some View {
        let artifact = detail.artifact
        let number = version.version
        let isLatest = number == artifact.version
        // 고치는 동안 다른 판으로 가면 쓰던 글이 가려진다.
        let isFree = model.editing == nil
        return VStack(alignment: .leading, spacing: 0) {
            Button { session.show(number, model: model, state: state) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("\(number)판\(isLatest ? " (최신)" : "")").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        Text(ArtifactDate.text(version.createdAt)).foregroundStyle(palette.cardSubtle)
                    }
                    .lineLimit(1)
                    Text(ArtifactViewerText.note(version)).foregroundStyle(palette.cardSubtle).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.hejo)
            .disabled(!isFree)
            .accessibilityIdentifier("artifact.versions.show.\(number)")
            if artifact.kind != .file, number > 1 || !isLatest {
                HStack(spacing: 4) {
                    if number > 1 {
                        ArtifactViewerAct(
                            title: "\(number - 1)판과 비교", identifier: "artifact.versions.compare.\(number)", weight: .semibold, height: 28, enabled: isFree
                        ) { session.compare(number, model: model, state: state) }
                    }
                    if !isLatest, artifact.trashedAt == nil {
                        ArtifactViewerAct(
                            title: "이 판으로 되돌리기", identifier: "artifact.versions.revert.\(number)", weight: .semibold, height: 28,
                            enabled: isFree && !session.isReverting && model.working == nil
                        ) { session.revert(to: number, model: model, state: state) }
                    }
                }
                .padding(EdgeInsets(top: 8, leading: -6, bottom: -4, trailing: -6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 11))
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(number == model.shownVersion?.version ? palette.accent : palette.agentBubbleBorder, lineWidth: 1))
    }
}

// MARK: 정보

private struct ArtifactInfoPane: View {
    @Environment(\.palette) private var palette
    let detail: ArtifactDetail
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    private var artifact: Artifact { detail.artifact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                facts.padding(.bottom, 6)
                daily
                switchBox(
                    "고정", identifier: "artifact.info.pin", isOn: artifact.pinned, text: "대화를 지워도 이 결과물은 남아요."
                ) { on in await model.perform(on ? .pin : .unpin, ids: [artifact.id]) }
                if artifact.kind == .web {
                    box {
                        Text("외부 접속 막힘").fontWeight(.semibold)
                        Text("이 웹페이지는 인터넷, 내 파일, 대화 내용에 접근할 수 없어요.").foregroundStyle(palette.cardSubtle)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 11) {
            fact("나온 대화") {
                if let topicID = artifact.topicID {
                    ArtifactViewerLink(title: "\(artifact.flightCode) 대화 열기", identifier: "artifact.info.topic") {
                        Task { await model.goToTopic(topicID) }
                    }
                } else {
                    Text("\(artifact.flightCode), 지워진 대화")
                }
            }
            fact("게이트") { Text(artifact.projectName) }
            fact("만든 직원") { Text(model.personName(artifact.profile)) }
            fact("종류") { Text(artifact.file.map { "\($0.formatName) 파일, \($0.sizeText)" } ?? artifact.kind.name) }
            fact("묶음") { collections }
        }
    }

    private var collections: some View {
        let names = model.collections.filter { artifact.collectionIDs.contains($0.id) }.map(\.name)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(names.isEmpty ? "없음" : names.joined(separator: ", "))
            if artifact.trashedAt == nil {
                Menu { ArtifactCollectionMenu(ids: [artifact.id], model: model, state: state) } label: {
                    Text("바꾸기").fontWeight(.semibold).underline()
                }
                .menuStyle(.button)
                .buttonStyle(.hejo)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("묶음 바꾸기")
                .accessibilityIdentifier("artifact.info.collections")
            }
        }
    }

    private var daily: some View {
        let lock = ArtifactViewerText.dailyLock(detail, reviseLock: model.reviseLock)
        let text = lock ?? (artifact.daily
            ? "\(ArtifactViewerText.subject(model.personName(artifact.profile))) 정한 일정에 맞춰 새 판을 만들어요. 예약 화면에서 일정을 확인하세요."
            : "지출이나 날씨처럼 계속 바뀌는 내용에 켜 두세요.")
        return switchBox("매일 새로 만들기", identifier: "artifact.info.daily", isOn: artifact.daily, text: text, enabled: lock == nil) { on in
            await model.setDaily(artifact.id, on: on)
        }
    }

    private func fact(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).foregroundStyle(palette.cardSubtle).frame(width: 92, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func switchBox(
        _ title: String, identifier: String, isOn: Bool, text: String, enabled: Bool = true, change: @escaping @MainActor (Bool) async -> Void
    ) -> some View {
        box {
            HStack(spacing: 10) {
                Text(title).fontWeight(.semibold)
                Spacer(minLength: 0)
                // 켜짐은 모델의 값만 따른다. 바꾸지 못하면 제자리로 돌아온다.
                Toggle(title, isOn: Binding(get: { isOn }, set: { on in Task { await change(on) } }))
                    .toggleStyle(.switch).labelsHidden().tint(ArtifactViewerColors.amber)
                    .disabled(!enabled)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(identifier)
            }
            Text(text).foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func box(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
    }
}
