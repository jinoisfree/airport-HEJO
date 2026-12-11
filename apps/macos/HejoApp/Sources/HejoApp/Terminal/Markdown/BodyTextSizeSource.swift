// HEJO v1-1 신규(갈래 FONT, REQ-HV11-14). 저장된 본문 글자 크기(`BodyTextSize`)를 채팅 서식에 전한다.
// 크기 원본은 하나다: `MarkdownMetrics.referenceBodySize`(13.5)가 기준이고, 저장값은 그 기준에 곱하는 배율로만 쓴다.
// UserDefaults의 변경 알림을 들어 값이 바뀌면 이미 그려진 말풍선도 곧바로 다시 그린다(창을 다시 열 필요 없음).
// 키에 점이 들어 있어 KVO(`@AppStorage`가 쓰는 방식)로는 관찰하지 않고 변경 알림을 쓴다.
import Combine
import Foundation

@MainActor
final class BodyTextSizeSource: ObservableObject {
    /// 앱 전체가 쓰는 원본(표준 UserDefaults). 시험은 격리된 저장소로 따로 만든다.
    static let shared = BodyTextSizeSource(defaults: .standard)

    @Published private(set) var size: BodyTextSize

    private let defaults: UserDefaults
    private let center: NotificationCenter
    nonisolated(unsafe) private var token: NSObjectProtocol?

    init(defaults: UserDefaults, center: NotificationCenter = .default) {
        self.defaults = defaults
        self.center = center
        size = BodyTextSize.read(from: defaults)
        token = center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reload() }
            } else {
                Task { @MainActor in self?.reload() }
            }
        }
    }

    deinit {
        if let token { center.removeObserver(token) }
    }

    /// 저장값을 다시 읽는다. 같으면 알리지 않는다.
    func reload() {
        let latest = BodyTextSize.read(from: defaults)
        if latest != size { size = latest }
    }

    /// 기준 13.5에 대한 배율(기본 설정이면 정확히 1).
    var scale: CGFloat { CGFloat(size.rawValue) / MarkdownMetrics.referenceBodySize }

    /// 서식 값의 본문 크기(`MessageTextStyle.bodySize`)에 설정 배율을 곱한 실제 본문 크기.
    func effectiveBodySize(for styleBodySize: CGFloat) -> CGFloat {
        size == .standard ? styleBodySize : styleBodySize * scale
    }
}
