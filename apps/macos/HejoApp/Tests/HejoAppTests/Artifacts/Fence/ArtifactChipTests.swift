// 채팅 칩: 상태별 글, 크기, 누르기, 본문 조각과 함께 쌓기.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("아티팩트 칩", .serialized, .oneWindow)
struct ArtifactChipTests {
    private static let long = String(repeating: "아주 긴 제목 ", count: 20)

    private func chip(_ state: ArtifactChipModel.State, title: String = "여행 일정", kind: ArtifactKind = .document) -> ArtifactChipModel {
        ArtifactChipModel(title: title, kind: kind, state: state)
    }

    private func size<V: View>(_ view: V) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func 상태마다_아래_줄이_다르다() {
        #expect(ArtifactChip.detail(chip(.saved(artifactID: "art_1", version: 1))) == "문서")
        #expect(ArtifactChip.detail(chip(.saved(artifactID: "art_1", version: 3), kind: .table)) == "표, 3판")
        #expect(ArtifactChip.detail(chip(.making)) == "만드는 중")
        #expect(ArtifactChip.detail(chip(.fileMissing, kind: .file)) == "파일을 가져오지 못했어요")
        // 만드는 중에만 움직이고, 동작 줄이기면 멈춘다.
        #expect(ArtifactChip.isMoving(chip(.making), reduceMotion: false))
        #expect(!ArtifactChip.isMoving(chip(.making), reduceMotion: true))
        #expect(!ArtifactChip.isMoving(chip(.fileMissing), reduceMotion: false))
    }

    @Test func 크기는_상태와_제목_길이에_흔들리지_않고_좁으면_줄어든다() {
        let states: [ArtifactChipModel.State] = [.making, .saved(artifactID: "art_1", version: 2), .fileMissing]
        for state in states {
            for title in ["표", Self.long] {
                let view = ArtifactChip(chip: chip(state, title: title), open: { _, _ in })
                #expect(size(view) == CGSize(width: 276, height: 56))
                #expect(size(view.frame(width: 180)) == CGSize(width: 180, height: 56))
            }
        }
    }

    @Test func 저장된_것만_누를_수_있다() async throws {
        var opened: [String] = []
        func press(_ state: ArtifactChipModel.State, wait: Duration = .milliseconds(300)) async {
            let view = ArtifactChip(chip: chip(state), open: { opened.append("\($0) \($1)") })
            let window = RowInteraction.show(view.frame(width: 300, height: 100), size: CGSize(width: 300, height: 100))
            defer { RowInteraction.close(window) }
            await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: CGPoint(x: 150, y: 50)))
            _ = await waitUntil(timeout: wait) { !opened.isEmpty }
        }
        await press(.making)
        await press(.fileMissing)
        #expect(opened.isEmpty)
        await press(.saved(artifactID: "art_1", version: 2), wait: .seconds(5))
        #expect(opened == ["art_1 2"])
    }

    /// 채팅 말풍선처럼 글 조각과 칩을 세로로 쌓는다. 통합 담당이 `MessageBodyText`에 끼울 모양이다.
    private struct Stack: View {
        let pieces: [ArtifactChatPiece]

        var body: some View {
            ShrinkWrapLayout {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                        switch piece {
                        case .markdown(let text):
                            FormattedMessageText(source: text, style: .standard, onMention: { _ in }, onFlight: { _ in })
                        case .chip(let chip): ArtifactChip(chip: chip, open: { _, _ in })
                        }
                    }
                }
            }
        }
    }

    @Test func 글_조각과_쌓아도_높이가_맞고_넘치지_않는다() {
        let intro = String(repeating: "일정을 정리했어요. ", count: 12), end = "- 하나\n- 둘"
        let saved = ArtifactChatPiece.chip(chip(.saved(artifactID: "art_1", version: 1), title: Self.long))
        for width: CGFloat in [220, 300, 600] {
            let height = { (pieces: [ArtifactChatPiece]) in size(Stack(pieces: pieces).frame(width: width)).height }
            let expected = height([.markdown(intro)]) + 8 + 56 + 8 + height([.markdown(end)])
            #expect(abs(height([.markdown(intro), saved, .markdown(end)]) - expected) < 1)
        }
        // 짧은 말풍선은 칩 폭까지만 넓어진다.
        #expect(size(Stack(pieces: [.markdown("끝"), saved])).width == 276)
    }
}
