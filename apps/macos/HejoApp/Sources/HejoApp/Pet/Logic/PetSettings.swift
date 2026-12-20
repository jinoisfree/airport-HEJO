// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: LocalStore의 펫 설정 항목과 PetSettingsWindow의 값 범위).
// 변경: JSON 파일 저장소 대신 UserDefaults에 둔다(주입 가능). 인증 정보·대화 내용은 저장하지 않는다.
import Foundation

/// 펫 설정. 개인 칸(UserDefaults)에만 있고 인증 정보는 두지 않는다.
struct PetSettings {
    static let defaultName = PetIdentity.defaultName
    static let scaleRange = 25.0...200.0
    static let defaultScalePercent = 100.0

    private enum Key {
        static let name = "hejo.pet.name"
        static let scale = "hejo.pet.scalePercent"
        static let bubbleAlwaysShown = "hejo.pet.bubbleAlwaysShown"
        static let bubbleReply = "hejo.pet.bubbleReplyEnabled"
        static let threeTap = "hejo.pet.threeTapEnabled"
        static let x = "hejo.pet.x"
        static let y = "hejo.pet.y"
        static let paused = "hejo.pet.paused"
        static let terminalWidth = "hejo.pet.terminalWidth"
        static let terminalHeight = "hejo.pet.terminalHeight"
        static let lastTerminalMode = "hejo.pet.lastTerminalMode"
        static let lightPinned = "hejo.pet.lightPinned"
        static func terminalFrame(_ mode: TerminalMode) -> String { "hejo.pet.terminalFrame.\(mode.rawValue)" }
    }

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var name: String {
        get {
            let stored = defaults.string(forKey: Key.name).map(PetIdentity.normalized) ?? ""
            return PetIdentity.validationMessage(for: stored) == nil ? stored : Self.defaultName
        }
        nonmutating set { defaults.set(PetIdentity.normalized(newValue), forKey: Key.name) }
    }
    /// 25~200%, 값이 없거나 이상하면 100%.
    var scalePercent: Double {
        get {
            guard let value = defaults.object(forKey: Key.scale) as? Double, value.isFinite else { return Self.defaultScalePercent }
            return min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, value))
        }
        nonmutating set { defaults.set(min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, newValue)), forKey: Key.scale) }
    }
    var scale: CGFloat { CGFloat(scalePercent) / 100 }
    var bubbleAlwaysShown: Bool {
        get { defaults.object(forKey: Key.bubbleAlwaysShown) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Key.bubbleAlwaysShown) }
    }
    /// 말풍선에서 바로 답하기(기본 켬).
    var bubbleReplyEnabled: Bool {
        get { defaults.object(forKey: Key.bubbleReply) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.bubbleReply) }
    }
    /// 세 손가락 탭(기본 켬). 비공개 프레임워크를 열지 못해도 이 값은 그대로이고 기능만 조용히 꺼진다.
    var threeTapEnabled: Bool {
        get { defaults.object(forKey: Key.threeTap) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.threeTap) }
    }
    /// 펫 자리(없으면 화면 오른쪽 아래).
    var position: CGPoint? {
        get {
            guard let x = defaults.object(forKey: Key.x) as? Double, let y = defaults.object(forKey: Key.y) as? Double,
                  x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }
        nonmutating set {
            if let newValue { defaults.set(Double(newValue.x), forKey: Key.x); defaults.set(Double(newValue.y), forKey: Key.y) }
            else { defaults.removeObject(forKey: Key.x); defaults.removeObject(forKey: Key.y) }
        }
    }
    /// 펫을 쉬게 한 상태(기본 꺼짐).
    var paused: Bool {
        get { defaults.object(forKey: Key.paused) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Key.paused) }
    }
    var lastTerminalMode: TerminalMode {
        get {
            guard let raw = defaults.object(forKey: Key.lastTerminalMode) as? String else { return .full }
            return TerminalMode(rawValue: raw) ?? .full
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.lastTerminalMode) }
    }

    var lightPinned: Bool {
        get {
            guard let value = defaults.object(forKey: Key.lightPinned) as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
            return value.boolValue
        }
        nonmutating set { defaults.set(newValue, forKey: Key.lightPinned) }
    }

    func terminalFrame(for mode: TerminalMode) -> CGRect? {
        TerminalFramePreferences(stored: defaults.object(forKey: Key.terminalFrame(mode)))?.frame
    }

    func setTerminalFrame(_ frame: CGRect, for mode: TerminalMode) {
        guard let valid = TerminalFramePreferences(frame: frame) else { return }
        defaults.set(valid.dictionary, forKey: Key.terminalFrame(mode))
        if mode == .full { terminalSize = frame.size }
    }

    /// 기존 전체 창 크기. 저장된 전체 프레임이 없을 때 첫 배치에 쓰며 구버전도 읽는다.
    var terminalSize: CGSize? {
        get {
            guard let w = defaults.object(forKey: Key.terminalWidth) as? Double,
                  let h = defaults.object(forKey: Key.terminalHeight) as? Double else { return nil }
            let size = CGSize(width: w, height: h)
            return TerminalFramePreferences.validSize(size) ? size : nil
        }
        nonmutating set {
            if let newValue, newValue.width.isFinite, newValue.height.isFinite {
                defaults.set(Double(newValue.width), forKey: Key.terminalWidth); defaults.set(Double(newValue.height), forKey: Key.terminalHeight)
            } else { defaults.removeObject(forKey: Key.terminalWidth); defaults.removeObject(forKey: Key.terminalHeight) }
        }
    }
}
