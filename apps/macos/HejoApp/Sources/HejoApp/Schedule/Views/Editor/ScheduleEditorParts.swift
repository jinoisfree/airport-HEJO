// 다섯 칸 창의 작은 부품: 이름표가 붙은 줄, 글 칸, 숫자 칸, 고르는 메뉴, 고른 것을 빼는 단추.
import SwiftUI

/// 창 안의 모든 글 칸이 함께 쓴다. 지금 쓰는 칸에서 아직 조합 중인 글(한글 마지막 글자)을 들고 있는다.
/// 저장 단추를 눌러도 조합은 끝나지 않으므로 저장 직전에 값에 넣는다.
@MainActor
final class ScheduleEditorPen {
    /// Esc를 눌렀다.
    let close: () -> Void
    private var write: (() -> Void)?

    init(close: @escaping () -> Void) { self.close = close }

    func hold(_ live: String, for text: Binding<String>) {
        write = live == text.wrappedValue ? nil : { text.wrappedValue = live }
    }

    func settle() {
        write?()
        write = nil
    }
}

private struct ScheduleEditorPenKey: EnvironmentKey {
    static let defaultValue: ScheduleEditorPen? = nil
}

extension EnvironmentValues {
    var scheduleEditorPen: ScheduleEditorPen? {
        get { self[ScheduleEditorPenKey.self] }
        set { self[ScheduleEditorPenKey.self] = newValue }
    }
}

/// 왼쪽 이름표와 오른쪽 값, 그 아래 설명.
struct ScheduleEditorRow<Content: View>: View {
    let label: String
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ScheduleEditorNote(label, size: 13).padding(.top, 6).frame(width: 112, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                ArtifactPickFlow { content }
                if let note { ScheduleEditorNote(note) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct ScheduleEditorNote: View {
    let text: String
    let size: CGFloat
    @Environment(\.palette) private var palette

    init(_ text: String, size: CGFloat = 12) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(text)
            .font(.system(size: size))
            .foregroundStyle(palette.cardSubtle)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ScheduleEditorField: View {
    let label: String
    @Binding var text: String
    var kind = SkillInputField.Kind.singleLine
    var placeholder = ""
    var width: CGFloat?
    let id: String
    var autofocus = false
    var onSubmit: () -> Void = {}
    @Environment(\.scheduleEditorPen) private var pen

    var body: some View {
        SkillInputField(kind: kind, label: label, text: $text, showsLabel: false, placeholder: placeholder, accessibilityID: id,
                        autofocus: autofocus, onSubmit: onSubmit, onCancel: { pen?.close() },
                        onLiveText: { pen?.hold($0, for: $text) })
            .frame(width: width)
    }
}

/// 숫자 칸. 숫자가 아니면 -1을 넣어 창이 저장을 막게 한다.
struct ScheduleEditorNumber: View {
    let label: String
    @Binding var value: Int?
    /// 빈 칸의 값.
    let blank: Int?
    var placeholder = ""
    let id: String
    @Local private var text: String

    init(label: String, value: Binding<Int?>, blank: Int?, placeholder: String = "", id: String) {
        self.label = label
        _value = value
        self.blank = blank
        self.placeholder = placeholder
        self.id = id
        _text = Local(wrappedValue: value.wrappedValue.map(String.init) ?? "")
    }

    var body: some View {
        ScheduleEditorField(label: label, text: Binding(get: { text }, set: {
            text = $0
            value = parse($0)
        }), placeholder: placeholder, width: 84, id: id)
            // 문장이나 다른 단추가 바꾼 값만 칸에 옮긴다.
            .onChange(of: value) { if parse(text) != value { text = value.map(String.init) ?? "" } }
    }

    private func parse(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        return digits.isEmpty ? blank : digits.allSatisfy(\.isNumber) ? Int(digits) ?? -1 : -1
    }
}

/// 누르면 고를 것이 펼쳐지는 칸.
struct ScheduleEditorMenu<Items: View>: View {
    let label: String
    let value: String
    let id: String
    @ViewBuilder let items: Items
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 7) {
                Text(value.count > 38 ? value.prefix(37) + "…" : value).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.composerDim)
            }
            .font(.system(size: 12.5)).foregroundStyle(palette.cardInk)
            .padding(.horizontal, 11).frame(height: 28)
            .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.composerBorder))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }
}

/// 메뉴의 한 줄. 고른 것에 표시가 붙는다.
struct ScheduleEditorItem: View {
    let title: String
    var selected = false
    let action: () -> Void

    init(_ title: String, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// 고른 것 하나. 누르면 빠진다.
struct ScheduleEditorPicked: View {
    let title: String
    let id: String
    let remove: () -> Void

    var body: some View {
        ScheduleChoice(selected: true, id: id, action: remove) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
        }
        .help("빼기")
        .accessibilityLabel("\(title) 빼기")
    }
}

/// 직원의 선택지를 읽는 중이거나 읽지 못했을 때.
struct ScheduleEditorChoicesNotice: View {
    let phase: ScheduleLoadPhase
    let retry: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        switch phase {
        case .ready: EmptyView()
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                ScheduleEditorNote("고를 수 있는 것을 읽고 있어요")
            }
        case .failed(let reason):
            HStack(spacing: 10) {
                Text("고를 수 있는 것을 읽지 못했어요. \(reason)").foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true)
                SchedulePill(title: "다시 읽기", id: "schedule.editor.retry", action: retry)
            }
            .font(.system(size: 12.5))
        }
    }
}
