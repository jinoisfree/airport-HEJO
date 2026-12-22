import SwiftUI

/// 문단을 눌러 그 문단의 마크다운을 고친다. 고치지 않은 문단은 한 글자도 바뀌지 않는다.
/// 스크롤을 스스로 하므로 바깥에서 스크롤로 감싸지 않는다(감싸면 보이지 않는 문단까지 그린다).
struct ArtifactDocumentEditor: View {
    @Binding var text: String
    var zoom: Int
    private let pasteboard: NSPasteboard
    @Local private var model = ArtifactEditorModel()

    init(text: Binding<String>, zoom: Int = 100, pasteboard: NSPasteboard = .general) {
        _text = text
        self.zoom = zoom
        self.pasteboard = pasteboard
    }

    private var scale: CGFloat {
        CGFloat(min(max(zoom, ArtifactPaper.zoomRange.lowerBound), ArtifactPaper.zoomRange.upperBound)) / 100
    }

    var body: some View {
        // 글은 다음 화면 갱신을 기다리지 않고 칠 때 바로 넘긴다(저장 단추가 늘 마지막 글을 본다).
        let _ = (model.write = { text = $0 })
        ScrollViewReader { proxy in
            ScrollView {
                ArtifactEditorSheet(model: model, scale: scale, pasteboard: pasteboard)
            }
            .onChange(of: model.reveal) { if let id = model.activeID { proxy.scrollTo(id) } }
        }
        .background(ArtifactEditorRest(model: model))
        .onAppear { model.reload(text) }
        .onChange(of: text) { model.reload(text) }
    }
}

/// 종이와 문단들. 글자를 칠 때는 다시 그리지 않는다(`document`는 문단을 떠날 때만 바뀐다).
private struct ArtifactEditorSheet: View {
    @Environment(\.palette) private var palette
    let model: ArtifactEditorModel
    let scale: CGFloat
    let pasteboard: NSPasteboard

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10 * scale) {
            ForEach(model.document.blocks) { block in
                ArtifactEditorRow(model: model, block: block, scale: scale, pasteboard: pasteboard)
            }
            Button { model.add() } label: {
                Label(model.document.blocks.isEmpty ? "첫 문단 쓰기" : "문단 추가", systemImage: "plus")
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(Color(hex: ArtifactPaper.dim))
                    .padding(.vertical, 6 * scale)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hejo(.row))
            .accessibilityIdentifier("artifact.edit.add")
        }
        .padding(ArtifactPaper.padding * scale)
        .frame(maxWidth: ArtifactPaper.width * scale)
        .background(Color(hex: ArtifactPaper.background), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            // 시안의 고치는 중 테두리(두께 2, 종이에서 4 떨어짐).
            RoundedRectangle(cornerRadius: 10).strokeBorder(palette.accent, lineWidth: 2).padding(-6).allowsHitTesting(false)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

private struct ArtifactEditorRow: View {
    let model: ArtifactEditorModel
    let block: ArtifactSegments.Block
    let scale: CGFloat
    let pasteboard: NSPasteboard
    @Local private var hovering = false

    var body: some View {
        let isActive = model.activeID == block.id
        Group {
            if isActive {
                ArtifactParagraphEditor(model: model, scale: scale, pasteboard: pasteboard, revision: model.revision, push: model.push)
            } else {
                ArtifactParagraphFace(source: block.text, scale: scale) { model.open(block.id, caret: $0) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(hex: ArtifactPaper.headerFill))
                .strokeBorder(Color(hex: ArtifactPaper.rule), lineWidth: isActive ? 1 : 0)
                .opacity(isActive ? 1 : hovering ? 0.7 : 0)
        }
        .padding(.horizontal, -10)
        .padding(.vertical, -5)
        .padding(.top, block.text.hasPrefix("#") ? 10 * scale : 0)
        .onHover { hovering = $0 }
    }
}
