// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI

/// 보안 입력 카드 화면 규칙(83~86차). 그리지 않고 시험할 수 있는 판정·문구만 둔다.
/// 상태(목록·전송·그림·선택)는 `SecureInputCenter`가 갖고, 이 규칙은 값·그림·키 ID를 받지 않는다.
enum SecureInputCardRules {
    /// 그림 숫자판 칸(계약: 3열, 첫 세 줄 + 마지막 줄 가운데).
    static let gridColumns = 3
    static let gridRows = 4

    /// 채팅창에 카드를 붙이는 조건. 전체·라이트 모드 모두 같다(명세 AC-UA-16, 그래서 모드를 받지 않는다).
    /// 쓰기 가능한 헤드 공간에서, 센터가 읽고 있는 주제를 보고 있을 때만 붙인다.
    static func isMounted(isHeadSelected: Bool, isHeadSpaceReadOnly: Bool, watchedTopicID: String?, topicID: String) -> Bool {
        isHeadSelected && !isHeadSpaceReadOnly && watchedTopicID == topicID
    }

    /// 키 열 개를 (줄, 열) 자리에 놓은 4×3 격자. 빈 자리와 허용되지 않은 자리는 nil이다.
    static func grid(_ keys: [SecureInputPictureKey]) -> [[SecureInputPictureKey?]] {
        var rows = Array(repeating: Array<SecureInputPictureKey?>(repeating: nil, count: gridColumns), count: gridRows)
        for key in keys where isKeySlot(row: key.row, column: key.column) && rows[key.row][key.column] == nil {
            rows[key.row][key.column] = key
        }
        return rows
    }

    /// 키가 놓일 수 있는 자리인지(첫 세 줄은 0~2열, 마지막 줄은 가운데만).
    static func isKeySlot(row: Int, column: Int) -> Bool {
        ((0..<3).contains(row) && (0..<gridColumns).contains(column)) || (row == gridRows - 1 && column == 1)
    }

    /// 고른 개수를 가린 점으로만 보인다(어떤 키인지는 보이지 않는다). 앞에서부터 채운다.
    static func dots(selectionCount: Int) -> [Bool] {
        let filled = min(max(selectionCount, 0), SecureInputPictureKey.selectionLength)
        return (0..<SecureInputPictureKey.selectionLength).map { $0 < filled }
    }

    /// 선택 상태의 읽기 문구(개수만).
    static func selectionText(count: Int) -> String {
        "\(SecureInputPictureKey.selectionLength)자리 중 \(min(max(count, 0), SecureInputPictureKey.selectionLength))자리 고름"
    }

    /// 그림 숫자판 보내기: 정확히 여섯 개를 골랐고 전송 중·만료가 아닐 때만.
    static func canSendPicture(selectionCount: Int, sending: Bool, expired: Bool) -> Bool {
        selectionCount == SecureInputPictureKey.selectionLength && !sending && !expired
    }

    /// 한 자리 지우기: 고른 것이 있고 전송 중·만료가 아닐 때만.
    static func canDeletePicture(selectionCount: Int, sending: Bool, expired: Bool) -> Bool {
        selectionCount > 0 && !sending && !expired
    }

    /// 그림 키를 저절로 (다시) 읽어야 하는지. 카드가 보이는 동안 키가 없고 전송·읽기 중이 아니며 직전 읽기가
    /// 실패하지 않았으면 읽는다(`400` 뒤나 `purgePictures()` 뒤에는 키가 비어 다시 받는다. 서버는 같은 배열을 준다).
    /// 실패 뒤에는 저절로 되풀이하지 않고 "다시 불러오기"로만 읽는다.
    static func needsPictureLoad(hasKeys: Bool, sending: Bool, loading: Bool, failed: Bool) -> Bool {
        !hasKeys && !sending && !loading && !failed
    }

    /// 카드 안 그림 자리의 상태.
    enum PictureStatus: Equatable {
        case loaded
        case loading
        case failed
    }

    /// 그림이 있으면 보이고, 없는데 실패 표시가 있으면 새 읽기가 진행 중이어도 실패다(센터는 성공할 때까지 실패 표시를
    /// 둔다. 대기 그림의 2초 재조회 때 문구가 깜박이지 않게). 그 밖(읽기 전·첫 읽기 중)은 불러오는 중이다.
    static func pictureStatus(hasPicture: Bool, loading: Bool, failed: Bool) -> PictureStatus {
        if hasPicture { return .loaded }
        return failed ? .failed : .loading
    }

    static func pictureStatusText(_ status: PictureStatus) -> String? {
        switch status {
        case .loaded: return nil
        case .loading: return pictureLoadingText
        case .failed: return pictureUnavailableText
        }
    }

    /// 글자·숫자판 입력 버튼: 형식이 맞고 전송 중·만료가 아닐 때만.
    static func canSubmitValue(_ value: String, mode: SecureInputMode, sending: Bool, expired: Bool) -> Bool {
        !sending && !expired && SecureInputRequest.isValidValue(value, mode: mode)
    }

    /// 대기 카드 표시 그림을 다시 읽는 간격.
    static let imageRefreshInterval: Duration = .seconds(2)

    static func title(_ item: SecureInputRequest) -> String {
        item.mode == .wait ? "인증 대기 · \(item.label)" : "보안 입력 · \(item.label)"
    }

    /// 출처는 모든 카드에 보인다. 비어 있으면 그렇다고 알린다.
    static func originText(_ origin: String) -> String {
        origin.isEmpty ? "출처를 확인할 수 없습니다" : origin
    }

    static func fieldPrompt(_ mode: SecureInputMode) -> String {
        mode == .keypad ? "숫자 입력" : "값 입력"
    }

    /// 형식이 틀린 값 아래에 보일 안내. 값 자체는 담지 않는다.
    static func formatHint(_ mode: SecureInputMode) -> String {
        mode == .keypad ? "숫자 0~9만 1~12자리 입력하세요." : "제어 문자 없이 1~64자로 입력하세요."
    }

    static let pictureGuide = "사이트 숫자판과 같은 그림을 순서대로 고르세요. 보내기 전에는 사이트에 아무것도 누르지 않습니다."
    static let waitGuide = "다른 곳(휴대폰·메일 등)에서 인증을 마친 뒤 완료를 누르세요. 완료는 인증 성공을 뜻하지 않으며 헤드가 사이트에서 확인합니다."
    static let pictureLoadingText = "그림을 불러오는 중"
    static let pictureUnavailableText = "그림을 불러올 수 없습니다"
    static let sendingText = "보내는 중"
}

/// 헤드 주제에서 입력창 위에 놓이는 보안 입력 카드 목록. 목록은 `TerminalModel`이 읽고(이 뷰는 읽지 않는다)
/// 이 뷰는 센터의 카드와 안내를 보인다. 화면을 떠나거나 보는 주제가 바뀌면 그림·키·선택 순서를 메모리에서 지운다
/// (카드는 목록에 남고, 다시 보이면 그림을 새로 받고 선택은 0개부터다). 각 카드의 입력값은 카드가 사라질 때 지운다.
struct SecureInputCards: View {
    let center: SecureInputCenter
    let topicID: String
    @Environment(\.palette) private var palette

    var body: some View {
        let empty = center.items.isEmpty && center.notice == nil
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.frame(height: 0)
            ForEach(center.items) { item in
                SecureInputCard(center: center, item: item)
            }
            if let notice = center.notice {
                Text(notice)
                    .font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat.secureInput.notice")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, empty ? 0 : 20)
        .padding(.bottom, empty ? 0 : 6)
        .onChange(of: topicID) { _, _ in center.purgePictures() }
        .onDisappear { center.purgePictures() }
    }
}

/// 보안 입력 카드 한 장: 자물쇠, 설명, 사이트 출처, 남은 시간, 방식별 본문.
struct SecureInputCard: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let expired = SecureInputCenter.isExpired(item, now: context.date)
            let sending = center.sending.contains(item.id)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: item.mode == .wait ? "hourglass" : "lock.fill").foregroundStyle(palette.accent)
                    Text(SecureInputCardRules.title(item))
                        .font(.system(size: 13, weight: .bold)).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(SecureInputCenter.remainingText(expires: item.expires, now: context.date))
                        .font(.mono(11)).foregroundStyle(palette.cardSubtle)
                        .accessibilityIdentifier("chat.secureInput.remaining")
                }
                Text(verbatim: SecureInputCardRules.originText(item.origin))
                    .font(.mono(11)).foregroundStyle(palette.cardSubtle)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("chat.secureInput.origin")
                switch item.mode {
                case .text, .keypad:
                    SecureInputValueBody(center: center, item: item, sending: sending, expired: expired)
                case .picture:
                    SecureInputPictureBody(center: center, item: item, sending: sending, expired: expired)
                case .wait:
                    SecureInputWaitBody(center: center, item: item, sending: sending, expired: expired)
                case .screen:
                    SecureScreenCard(center: center, item: item, sending: sending, expired: expired)
                }
                if sending && item.mode != .screen {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(SecureInputCardRules.sendingText).font(.mono(11)).foregroundStyle(palette.cardSubtle)
                    }
                    .accessibilityIdentifier("chat.secureInput.sending")
                }
                if item.mode != .wait {
                    Text(SecureInputCenter.privacyNote)
                        .font(.caption).foregroundStyle(palette.cardSubtle)
                }
            }
            .font(.system(size: 12)).foregroundStyle(palette.cardInk)
            .padding(12)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.accent, lineWidth: 1.5))
            .bubbleWidth(.card)
            .accessibilityIdentifier("chat.secureInput.card")
        }
    }
}

// MARK: 방식별 본문

private struct SecureScreenCard: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let sending: Bool
    let expired: Bool
    @Local private var presented = false
    @Local private var enlarged = false
    @Local private var value = ""
    @Local private var refresh = 0

    var body: some View {
        Group {
            if presented && !expired {
                SecureScreenView(center: center, item: item, value: $value, enlarged: $enlarged,
                                 expanded: false, refresh: { refresh += 1 })
                    .task(id: refresh) { await center.followScreen(item) }
                    .task(id: center.screenDeadlines[item.id]) {
                        guard let deadline = center.screenDeadlines[item.id] else { return }
                        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(center.now())))) }
                        catch { return }
                        center.expireScreen(item)
                    }
                    .onChange(of: editingOrigin) { _, _ in value = "" }
                    .sheet(isPresented: $enlarged) {
                        SecureScreenView(center: center, item: item, value: $value, enlarged: $enlarged,
                                         expanded: true, refresh: { refresh += 1 })
                            .padding(20)
                            .frame(minWidth: 560, idealWidth: 960, minHeight: 420, idealHeight: 680)
                    }
                    .onDisappear {
                        enlarged = false
                        value = ""
                        center.dismissScreen(item)
                    }
            } else {
                SecureInputActions {
                    SecureInputButton(title: "인증 화면 열기", primary: true, identifier: "chat.secureInput.openScreen") {
                        presented = true
                    }
                    .disabled(sending || expired)
                    .accessibilityHint("격리 창의 현재 화면과 사이트 주소를 표시합니다.")
                    SecureInputButton(title: "취소", identifier: "chat.secureInput.cancel") { cancel(center, item) }
                        .disabled(sending)
                }
            }
        }
        .onChange(of: item) { _, _ in presented = false }
    }

    private var editingOrigin: String? {
        guard case .ready(let frame, _) = center.screens[item.id] else { return nil }
        return frame.origin
    }
}

/// 카드 버튼 줄. 좁은 라이트 창에서는 세로로 접는다.
private struct SecureInputActions<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6, content: content).fixedSize()
            VStack(alignment: .leading, spacing: 6, content: content)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 카드 버튼 한 개(채팅 카드의 기존 버튼 모양: 주 동작은 호박색, 나머지는 테두리).
private struct SecureInputButton: View {
    let title: String
    var primary = false
    let identifier: String
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(minHeight: 26)
                .foregroundStyle(primary ? TerminalPalette.amberInk : palette.cardInk)
                .background(primary ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(primary ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .accessibilityIdentifier(identifier)
    }
}

/// 글자·숫자판: 숨김 입력 칸 + 입력·취소. 값은 이 뷰에만 있고 카드가 사라지면 지운다.
/// `400` 뒤처럼 카드가 남으면 값도 남아 고쳐서 다시 보낼 수 있다.
private struct SecureInputValueBody: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let sending: Bool
    let expired: Bool
    @Environment(\.palette) private var palette
    @Local private var value = ""

    var body: some View {
        let valid = SecureInputRequest.isValidValue(value, mode: item.mode)
        VStack(alignment: .leading, spacing: 6) {
            SecureField(SecureInputCardRules.fieldPrompt(item.mode), text: $value)
                .textFieldStyle(.roundedBorder)
                .textContentType(nil)
                .autocorrectionDisabled(true)
                .privacySensitive()
                .onSubmit(submit)
                .disabled(sending || expired)
                .accessibilityIdentifier("chat.secureInput.field")
            SecureInputActions {
                SecureInputButton(title: "입력", primary: true, identifier: "chat.secureInput.submit", action: submit)
                    .disabled(!SecureInputCardRules.canSubmitValue(value, mode: item.mode, sending: sending, expired: expired))
                SecureInputButton(title: "취소", identifier: "chat.secureInput.cancel") { cancel(center, item) }
                    .disabled(sending)
            }
            if !value.isEmpty && !valid {
                Text(SecureInputCardRules.formatHint(item.mode))
                    .font(.caption).foregroundStyle(palette.cardSubtle)
            }
        }
        .onDisappear { value = "" }
    }

    /// 형식·전송 중·만료 판정과 안내는 센터가 한다(눌렀는데 무표시인 경우가 없다).
    private func submit() {
        let value = value
        Task { await center.submit(item, value: value) }
    }
}

/// 그림 숫자판: 키 그림 격자, 가린 선택 개수, 한 자리 지우기, 취소, 여섯 자리에서만 켜지는 보내기.
/// 보내기 전에는 사이트에 아무것도 누르지 않는다(고른 순서는 센터 메모리에만 있다).
private struct SecureInputPictureBody: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let sending: Bool
    let expired: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let keys = center.pictureKeys(for: item.id)
        let count = center.selectionCount(for: item.id)
        let status = SecureInputCardRules.pictureStatus(
            hasPicture: keys != nil, loading: center.loadingPictures.contains(item.id),
            failed: center.pictureFailed(for: item.id))
        VStack(alignment: .leading, spacing: 8) {
            Text(SecureInputCardRules.pictureGuide).font(.caption).foregroundStyle(palette.cardSubtle)
                .fixedSize(horizontal: false, vertical: true)
            if let keys {
                keyGrid(keys)
            } else if status == .failed {
                HStack(spacing: 8) {
                    Text(SecureInputCardRules.pictureUnavailableText).font(.mono(11)).foregroundStyle(palette.cardSubtle)
                        .accessibilityIdentifier("chat.secureInput.pictureStatus")
                    SecureInputButton(title: "다시 불러오기", identifier: "chat.secureInput.reload") {
                        Task { await center.loadPicture(item) }
                    }
                    .disabled(sending || expired || center.loadingPictures.contains(item.id))
                }
            } else {
                Text(SecureInputCardRules.pictureLoadingText).font(.mono(11)).foregroundStyle(palette.cardSubtle)
                    .accessibilityIdentifier("chat.secureInput.pictureStatus")
            }
            HStack(spacing: 6) {
                ForEach(Array(SecureInputCardRules.dots(selectionCount: count).enumerated()), id: \.offset) { _, filled in
                    Circle()
                        .fill(filled ? palette.cardInk : Color.clear)
                        .overlay(Circle().strokeBorder(palette.cardInk.opacity(0.4), lineWidth: 1))
                        .frame(width: 9, height: 9)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SecureInputCardRules.selectionText(count: count))
            .accessibilityIdentifier("chat.secureInput.dots")
            SecureInputActions {
                SecureInputButton(title: "보내기", primary: true, identifier: "chat.secureInput.send") {
                    Task { await center.submitSelection(item) }
                }
                .disabled(!SecureInputCardRules.canSendPicture(selectionCount: count, sending: sending, expired: expired))
                SecureInputButton(title: "한 자리 지우기", identifier: "chat.secureInput.deleteLast") {
                    center.deleteLast(for: item)
                }
                .disabled(!SecureInputCardRules.canDeletePicture(selectionCount: count, sending: sending, expired: expired))
                SecureInputButton(title: "취소", identifier: "chat.secureInput.cancel") { cancel(center, item) }
                    .disabled(sending)
            }
        }
        // 보일 때, 그리고 키가 비었을 때(400 뒤·다른 화면의 purgePictures 뒤) 키를 다시 받는다.
        // 읽기 실패는 다시 불러오기로만 재시도한다(되풀이 없음).
        .task { loadIfNeeded() }
        .onChange(of: needsLoad) { _, needs in if needs { loadIfNeeded() } }
    }

    private var needsLoad: Bool {
        SecureInputCardRules.needsPictureLoad(
            hasKeys: center.pictureKeys(for: item.id) != nil, sending: center.sending.contains(item.id),
            loading: center.loadingPictures.contains(item.id), failed: center.pictureFailed(for: item.id))
    }

    private func loadIfNeeded() {
        guard needsLoad else { return }
        Task { await center.loadPicture(item) }
    }

    /// 키를 (줄, 열) 자리에 놓는다. 고른 키는 표시하지 않는다(눌림 반응만 잠깐 보인다).
    private func keyGrid(_ keys: [SecureInputPictureKey]) -> some View {
        let rows = SecureInputCardRules.grid(keys)
        return VStack(spacing: 6) {
            ForEach(0..<rows.count, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(0..<rows[row].count, id: \.self) { column in
                        if let key = rows[row][column] {
                            Button { center.select(key.id, for: item) } label: {
                                keyImage(key.png)
                                    .frame(width: 52, height: 40)
                                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.14), lineWidth: 1))
                            }
                            .buttonStyle(.hejo)
                            .disabled(sending || expired)
                            .accessibilityLabel("그림 키 \(row + 1)줄 \(column + 1)칸")
                            .accessibilityIdentifier("chat.secureInput.key")
                        } else {
                            Color.clear.frame(width: 52, height: 40)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func keyImage(_ png: Data) -> some View {
        if let image = NSImage(data: png) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(4)
        } else {
            Image(systemName: "questionmark").foregroundStyle(palette.cardSubtle)
        }
    }
}

/// 대기 카드: 안내, (있으면) QR·확인 숫자 그림, 완료·취소. 그림은 보이는 동안 약 2초마다 다시 받는다.
private struct SecureInputWaitBody: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let sending: Bool
    let expired: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SecureInputCardRules.waitGuide).font(.caption).foregroundStyle(palette.cardSubtle)
                .fixedSize(horizontal: false, vertical: true)
            if item.image {
                picture
                    .task(id: item.id) {
                        while !Task.isCancelled {
                            await center.loadPicture(item)
                            do { try await Task.sleep(for: SecureInputCardRules.imageRefreshInterval) } catch { return }
                        }
                    }
            }
            SecureInputActions {
                SecureInputButton(title: "완료", primary: true, identifier: "chat.secureInput.done") {
                    Task { await center.finish(item) }
                }
                .disabled(sending || expired)
                SecureInputButton(title: "취소", identifier: "chat.secureInput.cancel") { cancel(center, item) }
                    .disabled(sending)
            }
        }
    }

    @ViewBuilder private var picture: some View {
        if let data = center.image(for: item.id), let image = NSImage(data: data) {
            Image(nsImage: image).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                .frame(maxWidth: 220, maxHeight: 220)
                .padding(6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("인증 그림")
                .accessibilityIdentifier("chat.secureInput.image")
        } else {
            // 그림을 못 받았거나(카드별 실패 표시) 그림을 풀 수 없으면 실패 문구, 받기 전·받는 중이면 불러오는 중.
            let status = SecureInputCardRules.pictureStatus(
                hasPicture: false, loading: center.loadingPictures.contains(item.id),
                failed: center.pictureFailed(for: item.id) || center.image(for: item.id) != nil)
            Text(SecureInputCardRules.pictureStatusText(status) ?? SecureInputCardRules.pictureUnavailableText)
                .font(.mono(11)).foregroundStyle(palette.cardSubtle)
                .accessibilityIdentifier("chat.secureInput.image")
        }
    }
}

/// 취소는 제출과 구별해 센터에 맡긴다(결과 안내도 센터가 낸다).
@MainActor
private func cancel(_ center: SecureInputCenter, _ item: SecureInputRequest) {
    Task { await center.cancel(item) }
}
