import HejoCore
import SwiftUI

/// 채팅 속 결과물 칩. 웹 보기를 쓰지 않는다. `open`이 `nil`이면 누를 수 없다.
struct ArtifactChip: View {
    /// 시안 `.chip`의 폭. 말풍선이 더 좁으면 줄어든다.
    static let width: CGFloat = 276

    let chip: ArtifactChipModel
    var open: ((_ artifactID: String, _ version: Int) -> Void)?
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    /// 제목 아래 한 줄. 판은 시안처럼 2판부터 붙인다.
    static func detail(_ chip: ArtifactChipModel) -> String {
        switch chip.state {
        case .saved(_, let version): version > 1 ? "\(chip.kind.name), \(version)판" : chip.kind.name
        case .making: "만드는 중"
        case .fileMissing: "파일을 가져오지 못했어요"
        }
    }

    static func isMoving(_ chip: ArtifactChipModel, reduceMotion: Bool) -> Bool { chip.state == .making && !reduceMotion }

    var body: some View {
        if case .saved(let artifactID, let version) = chip.state, let open {
            Button { open(artifactID, version) } label: { card }
                .buttonStyle(.hejo)
                .help(chip.title)
                .accessibilityLabel("\(chip.title), \(Self.detail(chip)), 열기")
                .accessibilityIdentifier("artifact.chip.open")
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(chip.title), \(Self.detail(chip))")
                .accessibilityIdentifier("artifact.chip.status")
                .help(chip.title)
        }
    }

    private var card: some View {
        HStack(spacing: 10) {
            // 종이 위의 종류 그림. 만드는 중·저장됨·실패의 높이가 같아 상태가 바뀌어도 채팅이 밀리지 않는다.
            Image(systemName: chip.kind.symbol)
                .font(.system(size: 18))
                .foregroundStyle(Color(hex: ArtifactPaper.dim))
                .symbolEffect(.pulse, isActive: Self.isMoving(chip, reduceMotion: reduceMotion))
                .frame(width: 54, height: 42)
                .background(Color(hex: ArtifactPaper.background), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(chip.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.cardInk)
                Text(Self.detail(chip)).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
            }
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(7)
        .frame(minWidth: 0, idealWidth: Self.width, maxWidth: Self.width)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
    }
}
