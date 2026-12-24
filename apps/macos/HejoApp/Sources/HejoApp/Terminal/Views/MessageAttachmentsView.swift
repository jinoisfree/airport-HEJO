import HejoCore
import SwiftUI

/// 사용자 말풍선과 헤드 답의 첨부. 사진은 축소본 타일로, 파일은 이름 칩으로 그린다.
/// 사진은 `AttachmentPhotoStore`가 처음 보일 때 한 번 읽어 메모리에만 둔다.
struct MessageAttachmentsView: View {
    let attachments: [Attachment]
    @Environment(\.isLightTerminal) private var light
    var topicID: String?
    var photos: AttachmentPhotoStore?
    var isSearchResult = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(attachments) { attachment in
                if !light, attachment.kind == .image, let topicID, let photos {
                    MessagePhotoTile(
                        attachment: attachment,
                        key: AttachmentPhotoStore.Key(topicID: topicID, attachmentID: attachment.id),
                        photos: photos,
                        label: photoLabel(attachment.name))
                } else {
                    MessageFileChip(attachment: attachment)
                }
            }
            if light && !attachments.isEmpty {
                Text("파일 이름만 확인할 수 있어요")
                    .font(.system(size: 11))
                    .accessibilityIdentifier("chat.attachment.metadataOnly")
            }
        }
    }

    /// 답에 붙은 사진은 부탁한 결과 사진(`결과 화면.jpg`)과 검색 결과 사진을 이름으로 구별한다.
    private func photoLabel(_ name: String) -> String {
        guard isSearchResult else { return "보낸 사진 \(name)" }
        return name == "결과 화면.jpg" ? "결과 화면" : "검색 결과 화면"
    }
}

/// 파일 첨부 칩(아이콘과 이름).
struct MessageFileChip: View {
    let attachment: Attachment

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc")
            Text(verbatim: attachment.name).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .help(attachment.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("첨부 파일 \(attachment.name)")
    }
}

/// 사진 축소본 타일. 누르면 저장소의 확대 상태를 그 사진으로 바꾸고, 팝오버가 그 상태에 묶여 크게 보인다.
struct MessagePhotoTile: View {
    static let identifier = "chat.attachment.photo"
    static let failedText = "사진을 불러오지 못했어요"
    static let tileMaxSize = CGSize(width: 220, height: 160)
    static let enlargedMaxSide: CGFloat = 640

    let attachment: Attachment
    let key: AttachmentPhotoStore.Key
    let photos: AttachmentPhotoStore
    let label: String

    var body: some View {
        let state = photos.state(for: key)
        Button { Self.tap(photos, key) } label: {
            tile(state)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .help(attachment.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .failed ? "\(label), \(Self.failedText)" : label)
        .accessibilityIdentifier(Self.identifier)
        .accessibilityAddTraits(.isButton)
        .modifier(LoadsPhotoWhenVisible(photos: photos, key: key))
        .popover(isPresented: Self.presentation(photos, key)) {
            if let image = photos.image(for: key) {
                let size = Self.fit(image, max: CGSize(width: Self.enlargedMaxSide, height: Self.enlargedMaxSide))
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .padding(8)
                    .accessibilityLabel(label)
            }
        }
    }

    @ViewBuilder private func tile(_ state: AttachmentPhotoStore.State) -> some View {
        switch state {
        case .loaded(let image):
            let size = Self.fit(image, max: Self.tileMaxSize)
            Image(decorative: image, scale: 1).resizable().interpolation(.high)
                .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                .frame(maxWidth: size.width)
        case .loading, .failed:
            let failed = state == .failed
            VStack(spacing: 4) {
                Image(systemName: failed ? "exclamationmark.triangle" : "photo")
                Text(verbatim: failed ? Self.failedText : attachment.name)
                    .font(.caption2).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: 160)
            .frame(height: 100)
            .background(.primary.opacity(0.1))
        }
    }

    /// 타일을 누른 동작: 그림이 있으면 저장소의 확대 상태를 이 사진으로 바꾸고, 잠시 실패한 사진이면 다시 읽게 한다.
    static func tap(_ photos: AttachmentPhotoStore, _ key: AttachmentPhotoStore.Key) {
        if photos.image(for: key) != nil { photos.enlarge(key) } else { photos.retry(key) }
    }

    /// 팝오버 표시 여부. `photos.enlarged == key`에 묶이고, 닫히면 확대 상태를 지운다.
    static func presentation(_ photos: AttachmentPhotoStore, _ key: AttachmentPhotoStore.Key) -> Binding<Bool> {
        Binding(
            get: { photos.enlarged == key },
            set: { shown in if !shown, photos.enlarged == key { photos.dismiss() } })
    }

    /// 그림 비율을 지키며 `max` 안에 들어가는 크기(작은 그림은 키우지 않는다, 1포인트 = 1화소 기준).
    static func fit(_ image: CGImage, max: CGSize) -> CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 0, height > 0 else { return .zero }
        let scale = min(max.width / width, max.height / height, 1)
        return CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }
}

/// 행이 화면에 보이는 동안에만 사진을 읽는다. 채팅은 화면 밖의 글도 배치하므로, 모두 읽으면 상한을 넘은 사진을 버리고 다시 읽기를 되풀이한다.
/// 화면 밖에 있거나 다시 읽는 동안에는 마지막으로 보인 높이를 지켜, 늦게 오거나 버려진 사진이 읽던 자리를 밀지 않게 한다.
struct LoadsPhotoWhenVisible: ViewModifier {
    let photos: AttachmentPhotoStore
    let key: AttachmentPhotoStore.Key
    @Environment(\.isRowVisible) private var isVisible

    func body(content: Content) -> some View {
        let isLoading = photos.state(for: key) == .loading
        content
            .frame(height: isVisible && !isLoading ? nil : photos.tileHeights[key])
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if isVisible || photos.tileHeights[key] == nil { photos.tileHeights[key] = height }
            }
            .task(id: isVisible ? photos.loadID(for: key) : nil) {
                if isVisible { await photos.load(key) }
            }
    }
}
