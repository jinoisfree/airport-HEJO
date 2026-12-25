// 헤드가 부탁받아 바꾼 설정(계약 5절 `SettingChange`, 6절 **헤드가 바꾸는 설정**): 답 아래의 바뀐 설정 줄과 묶음 확인 카드.
import HejoCore
import SwiftUI

/// 확인 카드 하나: `card_id`가 같고 아직 답을 기다리는 줄들. 처리된 줄은 카드에 넣지 않고 한 줄로 보인다.
struct SettingCard: Identifiable, Equatable {
    let id: String
    var changes: [SettingChange]

    /// 만든 순서대로, 카드 밖의 줄과 카드.
    static func split(_ changes: [SettingChange]) -> (lines: [SettingChange], cards: [SettingCard]) {
        var lines: [SettingChange] = []
        var cards: [SettingCard] = []
        for change in changes {
            guard change.state == .waiting, let id = change.cardID else {
                lines.append(change)
                continue
            }
            if let index = cards.firstIndex(where: { $0.id == id }) {
                cards[index].changes.append(change)
            } else {
                cards.append(SettingCard(id: id, changes: [change]))
            }
        }
        return (lines, cards)
    }

    /// 바꿀 줄의 id. 요청의 `only`로 그대로 보낸다.
    func picked(skipping skipped: Set<String>) -> [String] { changes.map(\.id).filter { !skipped.contains($0) } }

    func applyTitle(skipping skipped: Set<String>) -> String {
        if changes.count == 1 { return "바꾸기" }
        return picked(skipping: skipped).count == changes.count ? "모두 바꾸기" : "고른 것만 바꾸기"
    }

    var title: String { changes.count == 1 ? "이 설정을 바꿀까요?" : "설정 \(changes.count)개를 바꿀까요?" }
}

enum SettingChangeText {
    static let undoTitle = "되돌리기"
    static let denyTitle = "취소"

    /// "추론 (atlas)". 대상이 없으면 이름만.
    static func name(_ change: SettingChange) -> String {
        change.targetLabel.isEmpty ? change.label : "\(change.label) (\(change.targetLabel))"
    }

    static func values(_ change: SettingChange) -> String {
        [change.beforeLabel, change.afterLabel].filter { !$0.isEmpty }.joined(separator: " → ")
    }

    /// 줄 끝의 상태 글과 덧붙일 말. 이 앱이 모르는 상태와 카드 없이 기다리는 줄은 상태 글이 없다.
    /// `isUndoing`은 되돌리기를 맥 앱에 보내고 결과를 기다리는 줄이다.
    static func state(_ change: SettingChange, isUndoing: Bool = false) -> String? {
        let word: String? = switch change.state {
        case .applied: isUndoing ? "되돌리기를 맥 앱에 보냈어요" : "바꿈"
        case .sent: "맥 앱에 보냈어요"
        case .denied: "취소함"
        case .expired: "시간이 지나 취소됨"
        case .stale: "그 사이 값이 바뀌어 적용하지 않음"
        case .failed: "바꾸지 못함"
        case .unconfirmed: "결과를 확인하지 못함"
        case .undone: "되돌림"
        case .waiting, .unknown: nil
        }
        // 바뀐 것이 없는 줄에 카드의 주의(지우면 되돌릴 수 없음 등)를 남기면 바꾼 것처럼 읽힌다.
        let isUntouched = [.denied, .expired, .stale, .undone].contains(change.state)
        let parts = [word, isUntouched ? nil : note(change)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func note(_ change: SettingChange) -> String? {
        guard let note = change.note, !note.isEmpty else { return nil }
        return note
    }

    /// 화살표 대신 말로 읽는 글(VoiceOver).
    static func spoken(_ change: SettingChange) -> String {
        let before = change.beforeLabel.isEmpty ? "" : ", 이전 값 \(change.beforeLabel)"
        let after = change.afterLabel.isEmpty ? "" : ", 새 값 \(change.afterLabel)"
        return name(change) + before + after
    }
}

/// 헤드의 답 아래 설정 줄과 확인 카드.
struct SettingChangesView: View {
    let message: Message
    let changes: [SettingChange]
    /// 답한 직원의 표시 이름.
    let name: String
    let model: TerminalModel

    var body: some View {
        let parts = SettingCard.split(changes)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(parts.lines) { change in
                SettingChangeLine(change: change, message: message, model: model).bubbleWidth(.bubble)
            }
            ForEach(parts.cards) { card in
                SettingChangeCard(card: card, message: message, name: name, model: model).bubbleWidth(.card)
            }
        }
    }
}

/// 처리됐거나 카드가 없는 설정 한 줄. 위임 줄과 같은 테두리이고, 좁으면 접힌다.
struct SettingChangeLine: View {
    let change: SettingChange
    let message: Message
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let state = SettingChangeText.state(change, isUndoing: model.undoingSettings.contains(change.id))
        let name = Text(SettingChangeText.name(change)).fontWeight(.semibold).foregroundStyle(palette.cardInk)
        let ending = Text(state.map { "  \($0)" } ?? "").foregroundStyle(stateColor)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(name)  \(SettingChangeText.values(change))\(ending)")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel([SettingChangeText.spoken(change), state].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("chat.setting.line")
            if change.canUndo, change.state != .unknown {
                Button(SettingChangeText.undoTitle) { Task { await model.undoSettingChange(change, in: message) } }
                    .buttonStyle(.hejo)
                    .fontWeight(.medium)
                    .foregroundStyle(palette.isDark ? palette.accent : palette.ticketNumber)
                    .fixedSize()
                    .disabled(model.settingsInFlight.contains(change.id))
                    .accessibilityLabel("\(SettingChangeText.name(change)) \(SettingChangeText.undoTitle)")
                    .accessibilityIdentifier("chat.setting.undo")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.cardSubtle)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
    }

    private var stateColor: Color {
        switch change.state {
        case .applied: palette.ok
        case .failed: TerminalPalette.error
        default: palette.cardSubtle
        }
    }
}

/// 묶음 확인 카드. 허락 카드(`PendingCard`)와 같은 모양이다.
struct SettingChangeCard: View {
    let card: SettingCard
    let message: Message
    let name: String
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let skipped = model.skippedSettings
        let busy = model.settingsInFlight.contains(card.id)
        VStack(alignment: .leading, spacing: 8) {
            Text("CLEARANCE REQUEST · \(name)").font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.ticketNumber)
            Text(card.title).font(.system(size: 13, weight: .bold)).foregroundStyle(palette.cardInk)
            ForEach(card.changes) { change in row(change, isOn: !skipped.contains(change.id)).disabled(busy) }
            HStack(spacing: 6) {
                button(card.applyTitle(skipping: skipped), action: .apply, enabled: !busy && !card.picked(skipping: skipped).isEmpty)
                button(SettingChangeText.denyTitle, action: .deny, enabled: !busy)
            }
        }
        .padding(12)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0xF2A900), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("설정 확인 카드")
        .accessibilityIdentifier("chat.setting.card")
    }

    private func row(_ change: SettingChange, isOn: Bool) -> some View {
        let note = SettingChangeText.note(change)
        return Toggle(isOn: Binding(get: { isOn }, set: { _ in model.toggleSetting(change.id) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SettingChangeText.name(change)).font(.system(size: 12, weight: .semibold))
                // 서버 주소도 줄이지 않고 끝까지 접어 보인다.
                Text(SettingChangeText.values(change)).font(.system(size: 12))
                if let note {
                    // 되돌릴 수 없다는 안내도 여기로 온다.
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.isDark ? palette.accent : palette.ticketNumber)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(palette.cardInk)
            .padding(.leading, 4)
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel([SettingChangeText.spoken(change), note].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("chat.setting.pick")
    }

    private func button(_ title: String, action: SettingCardAction, enabled: Bool) -> some View {
        let applies = action == .apply
        return Button { Task { await model.answerSettingCard(card, in: message, action: action) } } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(minHeight: 28)
                .foregroundStyle(applies ? TerminalPalette.amberInk : palette.cardInk)
                .background(applies ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(applies ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.hejo).disabled(!enabled)
        .accessibilityIdentifier(applies ? "chat.setting.apply" : "chat.setting.deny")
    }
}
