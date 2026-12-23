// 스킬 장터의 공용 입력칸(핸드오프 5절). 검색·키·새로 만들기·고치기·가르치기의 모든 입력칸이 이 부품 하나를 쓴다.
// 겉모양(인자 이름·순서·기본값)은 다른 갈래가 쓰므로 바꾸지 않는다. 글 편집은 `SkillInputNSTextView`가 맡는다.
import AppKit
import SwiftUI

struct SkillInputField: View {
    enum Kind: Equatable {
        case singleLine
        /// 칸의 높이. 글이 넘치면 칸 안에서 스크롤한다.
        case multiLine(minHeight: CGFloat)
        case secret
    }

    let kind: Kind
    /// VoiceOver 이름이자 칸 위 이름표(`showsLabel`이 거짓이면 이름만).
    let label: String
    @Binding var text: String
    var showsLabel = true
    var placeholder = ""
    var help: String?
    var error: String?
    /// 넘은 글자 수를 보이기만 한다. 자르지 않는다.
    var limit: Int?
    var accessibilityID = ""
    var autofocus = false
    /// 폴더를 끌어 놓거나 `고르기`로 골라 경로를 넣는다. 꺼져 있으면 파일·폴더를 받지 않는다.
    var acceptsFolder = false
    /// 화면이 고르기 버튼을 따로 두면 끈다(버튼이 둘로 보이지 않게).
    var showsFolderButton = true
    /// 칸 앞에 둘 그림(검색 돋보기 등).
    var symbol: String?
    /// 시험은 이름 있는 클립보드를 넣는다.
    var pasteboard: NSPasteboard = .general
    /// 한 줄·비밀 칸의 Enter(한글 조합 중에는 부르지 않는다).
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    /// 글이 바뀔 때마다 조합 중인 글자까지 든 지금 글을 알린다(조합이 없을 때도 부른다). `text`는 조합이 끝난 글만 받는다.
    var onLiveText: ((String) -> Void)?

    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    /// 비밀 값을 보이는 중인가. 화면을 떠나면 다시 가린다.
    @Local private var revealed = false
    @Local private var focused = false
    /// 붙여 넣은 글을 바꿨거나 받지 않았을 때의 알림. 다음 입력 때 지운다.
    @Local private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsLabel {
                Text(label)
                    .font(.mono(10 * scale, .semibold))
                    .foregroundStyle(palette.dim)
                    .accessibilityHidden(true)
            }
            HStack(alignment: isMultiLine ? .top : .center, spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(palette.composerDim)
                        .accessibilityHidden(true)
                }
                SkillInputTextArea(
                    kind: kind, text: liveBinding, isMasked: !revealed, isEnabled: isEnabled, placeholder: placeholder, label: label,
                    accessibilityHelp: spokenHelp, announcement: shownError ?? notice ?? "", accessibilityID: accessibilityID,
                    autofocus: autofocus, acceptsFolder: acceptsFolder, pasteboard: pasteboard,
                    font: .systemFont(ofSize: 13 * scale), textColor: NSColor(isEnabled ? palette.composerInk : palette.composerDim),
                    placeholderColor: NSColor(palette.composerDim).withAlphaComponent(isEnabled ? 0.85 : 0.5),
                    onSubmit: onSubmit, onCancel: onCancel,
                    onNotice: { notice = $0 },
                    onMaskRequest: { DispatchQueue.main.async { revealed = false } },
                    onFocusChange: { value in DispatchQueue.main.async { focused = value } })
                if kind == .secret {
                    Button { revealed.toggle() } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .font(.system(size: 12 * scale))
                            .foregroundStyle(palette.composerDim)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.hejo)
                    .help(revealed ? "값 가리기" : "값 보기")
                    .accessibilityLabel(revealed ? "\(label) 값 가리기" : "\(label) 값 보기")
                    .accessibilityIdentifier(buttonID("reveal"))
                }
                if acceptsFolder, showsFolderButton {
                    Button("고르기", action: chooseFolder)
                        .buttonStyle(.hejo)
                        .font(.mono(11 * scale, .semibold))
                        .foregroundStyle(palette.composerInk)
                        .help("폴더를 골라 경로를 넣어요")
                        .accessibilityLabel("\(label) 폴더 고르기")
                        .accessibilityIdentifier(buttonID("folder"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(palette.composerBackground.opacity(isEnabled ? 1 : 0.4)))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(borderColor, style: StrokeStyle(lineWidth: focused ? 1.5 : 1, dash: isEnabled ? [] : [3, 3])))

            if let shownError { footnote(shownError, color: TerminalPalette.error) }
            if overflow > 0 { footnote(Self.overflowText(overflow, limit: limit ?? 0), color: TerminalPalette.error) }
            if let notice, notice != shownError { footnote(notice, color: palette.accent) }
            if let help, !help.isEmpty { footnote(help, color: palette.dim) }
        }
        .opacity(isEnabled ? 1 : 0.6)
        .onDisappear { revealed = false }
    }

    // V2 갈래가 조합 중인 글자까지 알리게 바꾼다.
    private var liveBinding: Binding<String> {
        Binding(get: { text }, set: { value in
            text = value
            onLiveText?(value)
        })
    }

    private func footnote(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11 * scale))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var isMultiLine: Bool { if case .multiLine = kind { true } else { false } }

    private var borderColor: Color {
        if shownError != nil || overflow > 0 { return TerminalPalette.error }
        return focused && isEnabled ? palette.accent : palette.composerBorder
    }

    /// 바깥이 준 오류가 먼저다. 없으면 비밀 칸의 가운데 줄바꿈을 알린다(그 값은 저장되지 않는다).
    private var shownError: String? {
        if let error, !error.isEmpty { return error }
        if kind == .secret, SkillSecretText.normalized(text) == .containsNewline { return SkillInputNotice.secretHasNewline }
        return nil
    }

    private var overflow: Int { Self.overflow(text, limit: limit) }

    /// VoiceOver가 칸에서 읽을 도움말: 오류, 넘은 수, 알림, 도움말 순서. 비밀 값은 들어가지 않는다.
    private var spokenHelp: String {
        var parts: [String] = []
        if let shownError { parts.append(shownError) }
        if overflow > 0 { parts.append(Self.overflowText(overflow, limit: limit ?? 0)) }
        if let notice, notice != shownError { parts.append(notice) }
        if let help, !help.isEmpty { parts.append(help) }
        return parts.joined(separator: ". ")
    }

    private func buttonID(_ suffix: String) -> String {
        "\(accessibilityID.isEmpty ? "skill.input" : accessibilityID).\(suffix)"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "고르기"
        let binding = $text
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            binding.wrappedValue = url.path
        }
    }

    /// 시스템 글자 크기 설정을 따른 배율.
    private var scale: CGFloat { Self.scale(for: typeSize) }

    static func scale(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: 0.85
        case .small: 0.9
        case .medium: 0.95
        case .large: 1
        case .xLarge: 1.1
        case .xxLarge: 1.2
        case .xxxLarge: 1.3
        case .accessibility1: 1.45
        case .accessibility2: 1.6
        case .accessibility3: 1.75
        case .accessibility4: 1.9
        case .accessibility5: 2
        @unknown default: 1
        }
    }

    /// 한도를 넘은 글자 수(넘지 않았으면 0). Hermes가 세는 방식(유니코드 글자 단위)과 같게 센다.
    static func overflow(_ text: String, limit: Int?) -> Int {
        guard let limit else { return 0 }
        return max(text.unicodeScalars.count - limit, 0)
    }

    static func overflowText(_ over: Int, limit: Int) -> String {
        "\(over.formatted())자 넘었어요 (최대 \(limit.formatted())자)"
    }
}

/// 붙여 넣은 키 다듬기: 앞뒤 공백·줄바꿈만 뗀다. 가운데 줄바꿈이 있거나 비었으면 저장하지 않는다.
enum SkillSecretText {
    enum Result: Equatable { case value(String), empty, containsNewline }

    static func normalized(_ raw: String) -> Result {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if trimmed.unicodeScalars.contains(where: CharacterSet.newlines.contains) { return .containsNewline }
        return .value(trimmed)
    }
}
