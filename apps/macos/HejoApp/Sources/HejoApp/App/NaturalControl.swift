import AppKit
import HejoCore

/// 터미널에서 사용자가 직접 입력한 한 문장만 받는다. 결과는 앱 안에서만 표시한다.
@MainActor
enum NaturalControl {
    private static func ask(_ detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "이 Mac의 HEJO 설정을 바꿀까요?"
        alert.informativeText = detail
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "변경")
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func handle(
        _ text: String, context: SettingsContext, confirm: @MainActor (String) -> Bool = ask
    ) -> String? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.contains(where: \.isNewline) else { return nil }
        let store = context.store, pet = context.pet, general = context.general

        func setting<T: Equatable>(
            _ anchor: SettingsAnchor, _ target: T?, read: () -> T, write: (T) -> Void,
            label: (T) -> String, issue: () -> String? = { nil }
        ) -> String {
            let before = read()
            let current = "\(anchor.title) · \(label(before))"
            guard let target, target != before else { return current }
            guard confirm("\(current) → \(label(target))") else { return "변경을 취소했어요." }
            guard read() == before else { return "확인하는 동안 설정이 바뀌었어요. 다시 요청해 주세요." }
            write(target)
            let actual = read()
            let result = "\(anchor.title) · \(label(actual))"
            if let issue = issue() { return "\(issue)\n\(result)" }
            return actual == target ? result : "적용을 확인하지 못했어요. \(result)"
        }

        // 이름은 따옴표 안에서만 받고 원래 대소문자와 공백을 보존한다.
        if let match = input.wholeMatch(of: #/펫\s*이름을?\s*["“]([^"“”]+)["”]\s*으?로\s*(?:바꿔|설정해|해)\s*(?:줘|주세요)?[.!]?/#) {
            let name = PetIdentity.normalized(String(match.1))
            if let error = PetIdentity.validationMessage(for: name) { return error }
            return setting(.petName, name, read: { pet.name }, write: { pet.commitName($0) }, label: { $0 })
        }

        let phrase = input.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: #"^(현재|지금)?(hejo|앱)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(줘요?|주세요)?[.!?]?$"#, with: "", options: .regularExpression)
        let query = #"(?:설정|상태|설정상태)?(?:알려|보여|조회해?|확인해?|뭐야|어때|얼마야)?"#
        let change = #"(?:으?로)?(?:바꿔|변경해|설정해|해|보여)?"#
        func value(_ subject: String, _ options: String, suffix: String = "") -> String? {
            let pattern = "^(?:\(subject))(?:을|를|이|가|은|는)?(?:(\(options))\(suffix)|\(query))$"
            guard let regex = try? Regex(pattern), let match = phrase.firstMatch(of: regex) else { return nil }
            return match[1].substring.map(String.init) ?? ""
        }
        func toggle(
            _ subject: String, _ anchor: SettingsAnchor, _ read: () -> Bool, _ write: (Bool) -> Void
        ) -> String? {
            guard let v = value(subject, "켜|꺼|활성화해|비활성화해") else { return nil }
            if anchor == .threeTap {
                let status = pet.threeTapStatus()
                if status.unavailable { return status.text }
            }
            let target = v.isEmpty ? nil : ["켜", "활성화해"].contains(v)
            return setting(anchor, target, read: read, write: write, label: { $0 ? "켬" : "끔" })
        }

        if let v = value("테마|화면모드", "다크(?:모드)?|어둡게|라이트(?:모드)?|밝게|시스템(?:따름)?", suffix: change)
            ?? value("(?=다크모드|라이트모드)", "다크모드|라이트모드", suffix: change) {
            let theme: ThemeChoice? = switch v {
            case "다크", "다크모드", "어둡게": .dark
            case "라이트", "라이트모드", "밝게": .light
            case "시스템", "시스템따름": .system
            default: nil
            }
            return setting(.theme, theme, read: { store.theme }, write: general.setTheme, label: { $0.title })
        }
        if let v = value("(?:채팅|본문)?글(?:자|씨)(?:크기)?|채팅", #"아주크게|크게|기본|작게|\d+(?:\.\d+)?(?:pt)?"#, suffix: change) {
            guard !v.isEmpty || !phrase.hasPrefix("채팅") || phrase.contains("글") else { return nil }
            let size = BodyTextSize.allCases.first {
                $0.title.replacingOccurrences(of: " ", with: "") == v || $0.rawValue == Double(v.replacingOccurrences(of: "pt", with: ""))
            }
            if !v.isEmpty && size == nil { return "선택 가능한 크기 · " + BodyTextSize.allCases.map(\.label).joined(separator: ", ") }
            return setting(.bodySize, size, read: { store.bodyTextSize }, write: { store.bodyTextSize = $0 }, label: { $0.label })
        }
        if let v = value("펫(?:크기)?", #"작게|크게|기본|\d+%"#, suffix: change) {
            let range = PetSettings.scaleRange
            let scale: Double? = switch v {
            case "작게": max(range.lowerBound, pet.scalePercent - 10)
            case "크게": min(range.upperBound, pet.scalePercent + 10)
            case "기본": PetSettings.defaultScalePercent
            default: Double(v.dropLast())
            }
            if !v.isEmpty && !(scale.map(range.contains) ?? false) {
                return "펫 크기는 \(Int(range.lowerBound))~\(Int(range.upperBound))%로 지정해 주세요."
            }
            return setting(.petSize, scale, read: { pet.scalePercent }, write: pet.setScale, label: { "\($0.formatted())%" })
        }
        if value("펫이름", "(?!)") != nil { return "펫 이름 · \(pet.name)" }
        if phrase == "펫위치초기화해" || phrase == "펫위치초기화" {
            return setting(.resetPet, .some(nil), read: { pet.settings.position }, write: { _ in pet.resetPosition() },
                           label: { $0 == nil ? "기본 위치" : "사용자 지정 위치" })
        }
        if let result = toggle("(?:펫)?말풍선(?:항상보이기)?", .bubble, { pet.bubbleAlwaysShown }, pet.setBubbleAlwaysShown) { return result }
        if let result = toggle("(?:말풍선에서)?바로답하기", .reply, { pet.bubbleReplyEnabled }, pet.setBubbleReplyEnabled) { return result }
        if let result = toggle("세손가락탭", .threeTap, { pet.threeTapEnabled }, pet.setThreeTapEnabled) { return result }
        if let result = toggle("메뉴막대(?:아이콘)?", .menuBar, { store.showMenuBarIcon }, general.setMenuBarIcon) { return result }
        if let result = toggle("알림소리", .sound, { store.notificationSound }, { store.notificationSound = $0 }) { return result }
        if let result = toggle("다시시도버튼|재시도버튼", .retry, { store.showMessageButtons }, { store.showMessageButtons = $0 }) { return result }
        if let v = value("알림(?:표시(?:방식)?)?", "시스템(?:알림)?|(?:펫)?말풍선", suffix: change), !v.isEmpty || phrase.hasPrefix("알림표시") {
            let display: NotificationDisplay? = v.isEmpty ? nil : (v.hasPrefix("시스템") ? .system : .petBubble)
            return setting(.display, display, read: { store.notificationDisplay },
                           write: { store.notificationDisplay = $0 }, label: { $0.title })
        }
        if let v = value("알림|(?:승인|허락|질문|답완료|완료|실패)알림", "켜|꺼") ?? (phrase == "중요한알림만받아" ? "중요" : nil) {
            var kinds = store.notificationPreferences.enabledKinds
            let all = NotificationKind.allCases
            let kind: NotificationKind? = switch phrase.first {
            case "승", "허": .approval
            case "질": .question
            case "답", "완": .completed
            case "실": .failed
            default: nil
            }
            if v == "중요" { kinds = [.approval, .question, .failed] }
            else if let kind {
                if v == "켜" { kinds.insert(kind) }
                if v == "꺼" { kinds.remove(kind) }
            } else if !v.isEmpty { kinds = v == "켜" ? Set(all) : [] }
            let result = setting(.events, kinds, read: { store.notificationPreferences.enabledKinds }, write: { enabled in
                for event in all where store.notifies(event) != enabled.contains(event) {
                    store.setNotifies(enabled.contains(event), for: event)
                }
            }, label: { enabled in
                enabled.isEmpty ? "모두 끔" : all.filter(enabled.contains).map(\.title).joined(separator: ", ")
            })
            return v.isEmpty ? "\(result) · \(store.notificationDisplay.title) · 소리 \(store.notificationSound ? "켬" : "끔")" : result
        }
        if let v = value("전송키|보내기키", "(?:(?:커맨드|command|⌘)\\+?)?(?:엔터|enter)", suffix: change) {
            let key: SendKeyChoice? = v.isEmpty ? nil : (["엔터", "enter"].contains(v) ? .enter : .commandEnter)
            return setting(.sendKey, key, read: { store.sendKey }, write: { store.sendKey = $0 }, label: { $0.title })
        }
        if let v = value("(?:응답중|답하는중에?)전송방식", "대기|끼워넣기", suffix: change) {
            let mode: ChatSendMode? = v.isEmpty ? nil : (v == "대기" ? .queue : .steer)
            return setting(.sendMode, mode, read: { store.defaultSendMode }, write: { store.defaultSendMode = $0 }, label: { $0.settingsTitle })
        }
        if let v = value("도구(?:·?스킬)?표시", "자세히|요약|꺼|끔", suffix: change) {
            let mode = ToolDisplayMode.allCases.first { $0.title == (v == "꺼" ? "끔" : v) }
            return setting(.toolDisplay, mode, read: { store.toolDisplay }, write: { store.toolDisplay = $0 }, label: { $0.title })
        }
        if let v = value("동작줄이기", "켜|꺼|시스템따름", suffix: change) {
            let mode: ReduceMotionSetting? = v.isEmpty ? nil : (v == "켜" ? .alwaysOn : .followSystem)
            return setting(.motion, mode, read: { store.reduceMotion }, write: general.setReduceMotion, label: { $0.title })
        }
        if let v = value("전역단축키", "켜|꺼") {
            let combo = store.hotKeyCombo
            return setting(.hotKey, v.isEmpty ? nil : v == "켜", read: { general.hotKeyActive }, write: {
                if store.hotKeyCombo == combo { general.setHotKeyEnabled($0) }
            }, label: { "\(combo.displayString) \($0 ? "켬" : "끔")" }, issue: { v == "켜" ? general.hotKeyMessage : nil })
        }
        if let v = value("로그인항목|(?:로그인할때|시작할때)(?:hejo)?", "켜|꺼|열어") {
            return setting(.loginItem, v.isEmpty ? nil : (v == "꺼" ? .disabled : .enabled), read: {
                general.refreshLoginItem()
                return general.loginItemStatus
            }, write: { general.setLaunchAtLogin($0.isOn) }, label: {
                switch $0 {
                case .enabled: "켬"
                case .disabled: "끔"
                case .requiresApproval: "시스템 승인 필요"
                case .unavailable(let reason): reason
                }
            }, issue: { general.loginItemMessage })
        }
        return nil
    }
}
