import HejoCore
import SwiftUI

/// 카드·줄·가방을 누르거나 Enter를 눌렀을 때. 고르는 중이면 고르고, 아니면 연다.
@MainActor
enum ArtifactGalleryPress {
    static func press(_ id: String, model: any ArtifactScreenModel) {
        guard var picked = model.selection else {
            Task { await model.open(id) }
            return
        }
        if picked.remove(id) == nil { picked.insert(id) }
        model.selection = picked
    }
}

/// 고르는 중의 네모 칸.
struct ArtifactTick: View {
    let picked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        shape.fill(picked ? Color(hex: 0xF2B01E) : Color(hex: 0x0C1522, opacity: 0.6))
            .overlay(shape.strokeBorder(picked ? Color(hex: 0xF2B01E) : .white, lineWidth: 2))
            .overlay {
                if picked { Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(TerminalPalette.amberInk) }
            }
            .frame(width: 26, height: 26)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 아직 안 열어 본 것의 점.
struct ArtifactNewDot: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Circle().fill(palette.isDark ? TerminalPalette.boardBlue : Color(hex: 0x2A78D6)).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

/// 검색에 걸린 앞뒤 글 한 줄.
struct ArtifactSnippetText: View {
    let match: String
    let query: String
    let ink: Color
    let mark: Color

    var body: some View {
        Text(ArtifactGalleryRules.snippet(match, query: query).reduce(into: AttributedString()) { text, part in
            var piece = AttributedString(part.text)
            if part.marked { piece.backgroundColor = mark }
            text += piece
        })
        .font(.system(size: 12)).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
    }
}

/// `···`. 내용은 오른쪽 클릭 메뉴와 같다.
struct ArtifactMoreButton: View {
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let identifier: String
    var ink = Color.white

    var body: some View {
        Menu {
            ArtifactItemMenu(artifact: artifact, model: model, state: state)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(ink)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.hejo).menuIndicator(.hidden).fixedSize()
        .help("더 보기").accessibilityLabel("\(artifact.title) 더 보기").accessibilityIdentifier(identifier)
    }
}

extension Artifact {
    /// 카드와 줄을 읽어 주는 말.
    @MainActor func spokenSummary(model: any ArtifactScreenModel, now: Date) -> String {
        [title, isUnread ? "새 결과물" : "", kindName, flightCode, model.personName(profile), ArtifactDate.text(updatedAt, now: now),
         pinned ? "고정함" : "", file == nil ? ArtifactGalleryRules.tail(self) : "", match ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: 카드

struct ArtifactCard: View {
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    /// 방향키가 와 있다.
    var focused = false
    let press: () -> Void
    @Local private var hovered = false

    private static let toolFill = Color(hex: 0x0C1522, opacity: 0.82)

    var body: some View {
        let picked = model.selection?.contains(artifact.id)
        let trashed = artifact.trashedAt != nil
        VStack(alignment: .leading, spacing: 8) {
            Button(action: press) {
                VStack(alignment: .leading, spacing: 9) {
                    face(lit: hovered || focused || picked == true)
                    caption
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.hejo)
            .accessibilityLabel(artifact.spokenSummary(model: model, now: now))
            .accessibilityAddTraits(picked == true ? .isSelected : [])
            .accessibilityIdentifier("artifact.card.open.\(artifact.id)")
            .overlay(alignment: .topTrailing) {
                if let picked {
                    ArtifactTick(picked: picked).padding(8)
                } else if !trashed {
                    tools
                }
            }
            if trashed, picked == nil {
                Button { Task { await model.perform(.restore, ids: [artifact.id]) } } label: { ArtifactOutlineLabel(title: "되살리기") }
                    .buttonStyle(.hejo).accessibilityLabel("\(artifact.title) 되살리기")
                    .accessibilityIdentifier("artifact.card.restore.\(artifact.id)")
            }
        }
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 14).stroke(palette.accent, lineWidth: 2).padding(-4).allowsHitTesting(false) }
        }
        .onHover { hovered = $0 }
        .contextMenu { ArtifactItemMenu(artifact: artifact, model: model, state: state) }
    }

    private func face(lit: Bool) -> some View {
        ArtifactThumbnail(artifact: artifact, model: model)
            .frame(maxWidth: .infinity).frame(height: 164)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(lit ? palette.accent : palette.line, lineWidth: 1.5))
            .offset(y: hovered && !reduceMotion ? -3 : 0)
            .overlay(alignment: .bottomLeading) { ArtifactBaggageTag(code: artifact.flightCode).padding(.leading, 10).padding(.bottom, 8) }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if artifact.isUnread { ArtifactNewDot() }
                Text(artifact.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1).help(artifact.title)
            }
            if let match = artifact.match {
                ArtifactSnippetText(match: match, query: model.query.search, ink: palette.dim, mark: palette.accent.opacity(0.4))
            }
            HStack(spacing: 6) {
                AvatarView(profile: artifact.profile, name: model.personName(artifact.profile), size: 16)
                Text("\(model.personName(artifact.profile)), \(ArtifactDate.text(artifact.updatedAt, now: now))").lineLimit(1)
                Spacer(minLength: 0)
                Text(ArtifactGalleryRules.tail(artifact)).lineLimit(1).fixedSize()
            }
            .font(.system(size: 12)).foregroundStyle(palette.dim)
        }
        .padding(.horizontal, 2)
    }

    /// 고정과 `···`. 고정한 것은 늘 보이고, 마우스를 올리면 `···`에 자리를 내준다.
    private var tools: some View {
        let shown = hovered || focused
        // 단추를 감추면 보조 기술에서도 사라지므로 색만 비운다.
        return ZStack(alignment: .topTrailing) {
            ArtifactMoreButton(artifact: artifact, model: model, state: state, identifier: "artifact.card.more.\(artifact.id)",
                               ink: shown ? .white : .clear)
                .background(shown ? Self.toolFill : .clear, in: RoundedRectangle(cornerRadius: 7))
            Button { Task { await model.perform(artifact.pinned ? .unpin : .pin, ids: [artifact.id]) } } label: {
                Image(systemName: artifact.pinned ? "pin.fill" : "pin").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(artifact.pinned ? TerminalPalette.boardAmber : shown ? .white : .clear)
                    .frame(width: 28, height: 28)
                    .background(shown || artifact.pinned ? Self.toolFill : .clear, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.hejo)
            .help(artifact.pinned ? "고정 풀기" : "고정하면 대화를 지워도 남아요")
            .accessibilityLabel(artifact.pinned ? "\(artifact.title) 고정 풀기" : "\(artifact.title) 고정")
            .accessibilityIdentifier("artifact.card.pin.\(artifact.id)")
            .offset(x: shown || !artifact.pinned ? -34 : 0)
        }
        .padding(8)
    }
}

/// 어느 편에서 나온 짐인지 보이는 수하물표.
private struct ArtifactBaggageTag: View {
    @Environment(\.palette) private var palette
    let code: String

    var body: some View {
        Text(code).font(.mono(11, .bold)).foregroundStyle(Color(hex: 0x24324A)).lineLimit(1)
            .padding(.horizontal, 7).padding(.top, 13).padding(.bottom, 5)
            .background {
                RoundedRectangle(cornerRadius: 4).fill(palette.isDark ? TerminalPalette.boardText : .white)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 2)
            }
            .overlay(alignment: .top) { Circle().fill(Color(hex: 0x7D8BA0)).frame(width: 5, height: 5).padding(.top, 5) }
            .allowsHitTesting(false)
    }
}

/// 테두리 단추의 글(시안의 `.btn`).
struct ArtifactOutlineLabel: View {
    @Environment(\.palette) private var palette
    let title: String

    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 32)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 1))
            .contentShape(Rectangle())
    }
}
