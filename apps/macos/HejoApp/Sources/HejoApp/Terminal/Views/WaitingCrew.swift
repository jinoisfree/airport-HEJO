import HejoCore
import SwiftUI

/// 헤드가 맡기고 기다리는 직원의 사진 묶음(주제 줄의 제목 옆). 한 명이면 크게, 여러 명이면 겹쳐 앞의 셋과 나머지 수를 보인다.
struct WaitingCrew: View {
    struct Person: Equatable {
        let profile: String
        let name: String
    }

    /// 묶음 오른쪽 아래의 작은 표시. 작업 중에는 없다.
    enum Badge: Equatable {
        case asking, failed, landed

        init?(status: TopicStatus, scene: WaitingScene?) {
            if scene == .landing { self = .landed; return }
            switch status {
            case .holding, .paging: self = .asking
            case .delayed: self = .failed
            case .boarding, .departed: return nil
            }
        }
    }

    static let maximumPhotos = 3
    static let overlap: CGFloat = 8

    let people: [Person]
    var badge: Badge?

    static func photoSize(count: Int) -> CGFloat { count == 1 ? 24 : 20 }

    var body: some View {
        let size = Self.photoSize(count: people.count)
        let hidden = people.count - Self.maximumPhotos
        HStack(spacing: -Self.overlap) {
            ForEach(people.prefix(Self.maximumPhotos), id: \.profile) { person in
                AvatarView(profile: person.profile, name: person.name, size: size)
                    .grayscale(badge == .failed ? 0.8 : 0)
                    .colorMultiply(badge == .failed ? Color(white: 0.75) : .white)
                    .background { ring }
            }
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.mono(9, .bold))
                    .foregroundStyle(Color(hex: 0xDFE6F0))
                    .padding(.horizontal, 3)
                    .frame(minWidth: size, minHeight: size)
                    .background(Color(hex: 0x2B3A55), in: Capsule())
                    .background { Capsule().fill(TerminalPalette.boardBackground).padding(-2) }
            }
        }
        .overlay(alignment: .bottomTrailing) { if let badge { mark(badge).offset(x: 6, y: 5) } }
        .fixedSize()
        .accessibilityHidden(true)
    }

    /// 겹친 사진을 가르는 안내판 색 테두리.
    private var ring: some View {
        Circle().fill(TerminalPalette.boardBackground).padding(-2)
    }

    private func mark(_ badge: Badge) -> some View {
        let (symbol, ink): (String, Color) = switch badge {
        case .asking: ("questionmark", BoardDisplayKind.paging.boardInk)
        case .failed: ("exclamationmark", BoardDisplayKind.error.boardInk)
        case .landed: ("checkmark", BoardDisplayKind.arrived.boardInk)
        }
        return Image(systemName: symbol)
            .font(.system(size: 7.5, weight: .black))
            .foregroundStyle(TerminalPalette.boardBackground)
            .frame(width: 12, height: 12)
            .background(ink, in: Circle())
            .background { ring }
    }
}

/// 줄 안에서 사진 묶음이 놓인 곳. 비행기가 이 둘레를 돈다.
struct WaitingCrewAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
