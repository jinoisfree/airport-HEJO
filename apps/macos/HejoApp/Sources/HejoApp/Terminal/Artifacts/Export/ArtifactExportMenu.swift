import HejoCore
import SwiftUI

/// '내보내기' 차림표의 내용. `Menu`나 오른쪽 클릭 메뉴 안에 넣는다. 결과와 실패는 `model.notice`로 알린다.
struct ArtifactExportMenu: View {
    let artifact: Artifact
    /// `nil`이면 최신 판.
    var version: Int?
    let model: any ArtifactScreenModel
    var exporter = ArtifactExporter()

    var body: some View {
        ForEach(ArtifactExporter.options(for: target)) { option in
            if option == .print { Divider() }
            Button(option.title) { Task { await run(option) } }
                .accessibilityIdentifier("artifact.export.\(option.rawValue)")
        }
    }

    /// 판마다 종류가 다를 수 있다. 보고 있는 판이면 그 판의 종류로 차림표를 만든다.
    private var target: Artifact {
        guard let shown = model.shownVersion, shown.artifactID == artifact.id, shown.version == version ?? artifact.version else { return artifact }
        var target = artifact
        target.kind = shown.kind
        target.file = shown.file
        return target
    }

    func run(_ option: ArtifactExportOption) async {
        let version = version ?? artifact.version
        do {
            let content = try await model.content(artifact.id, version: version)
            let result = try await exporter.run(option, artifact: artifact, content: content) {
                try await model.file(artifact.id, version: version).data
            }
            model.notice = ArtifactNotice(result.message)
        } catch {
            model.notice = ArtifactNotice(ArtifactExporter.message(for: error))
        }
    }
}
