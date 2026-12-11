// 무빙워크 화면의 시계 쪽: 화면이 그릴 때마다 받은 시각으로 계산을 한 걸음 진행하고, 2배 확대 전환의 진행 정도와
// 보이는 길이를 정한다. 구성(프로젝트·날짜·사람 수)이 바뀌면 장면을 새로 만들고, 확대·창 크기 변화에는 장면을 이어 간다.
import CoreGraphics
import Foundation

@MainActor
final class BeltRuntime {
    /// 그리는 방식: 움직임, 멈춤(창이 안 보이거나 벨트가 화면에 없음), 동작 줄이기(멈춘 한 장면).
    enum Mode: Equatable { case running, paused, still }

    /// 구성을 정하는 값. 이것이 바뀔 때만 장면을 새로 만든다.
    struct Key: Equatable {
        var seed: UInt32
        var count: Int
    }

    /// 한 번 그릴 값.
    struct Frame {
        var scene: BeltScene
        /// 벨트의 실제 폭(점). 확대 중에는 칸 폭과 그 2배 사이.
        var width: CGFloat
        /// 시안 단위 1의 점 수(`width ÷ 28`).
        var scale: CGFloat
        /// 확대 정도(0 = 실제 크기, 1 = 2배). 전환 중에는 그 사이.
        var zoom: Double
    }

    /// 확대·축소 전환 시간(초).
    static let zoomDuration = 0.2

    private(set) var simulation: BeltSimulation?
    private(set) var key: Key?
    /// 계산을 진행한 그리기 횟수(멈춤·동작 줄이기에서는 늘지 않는다).
    private(set) var steppedFrames = 0
    private(set) var zoomAmount: Double = 0
    private var lastDate: Date?
    private var still: (key: Key, length: CGFloat, scene: BeltScene)?
    private var day: (start: Date, end: Date, projectID: String?, seed: UInt32)?
    private let calendar: Calendar

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    /// 프로젝트·날짜·오늘 토큰에서 구성 값을 만든다(날짜는 하루 범위를 기억해 매번 다시 계산하지 않는다).
    func key(at date: Date, projectID: String?, tokens: Int?) -> Key {
        let seed: UInt32
        if let day, day.projectID == projectID, date >= day.start, date < day.end {
            seed = day.seed
        } else {
            let start = calendar.startOfDay(for: date)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            seed = BeltSeed.make(projectID: projectID, date: date, calendar: calendar)
            day = (start, end, projectID, seed)
        }
        return Key(seed: seed, count: BeltCrowd.count(forTokens: tokens))
    }

    /// 그릴 때마다 부른다. `running`일 때만 계산이 진행되고 확대 전환이 0.2초에 걸쳐 움직인다. 그 밖에는 확대가 바로 끝난다.
    func frame(at date: Date, key: Key, columnWidth: CGFloat, height: CGFloat, zoomed: Bool, mode: Mode) -> Frame {
        let target: Double = zoomed ? 1 : 0
        let elapsed = lastDate.map { max(0, date.timeIntervalSince($0)) } ?? 0
        if mode == .running {
            let move = elapsed / Self.zoomDuration
            zoomAmount = target > zoomAmount ? min(target, zoomAmount + move) : max(target, zoomAmount - move)
            lastDate = date
        } else {
            zoomAmount = target
            lastDate = nil
        }
        let eased = zoomAmount * zoomAmount * (3 - 2 * zoomAmount)
        let width = max(1, columnWidth) * (1 + CGFloat(eased) * (BeltMetrics.zoomFactor - 1))
        let scale = width / BeltMetrics.width
        let length = max(1, height / scale)

        if mode == .still {
            if let still, still.key == key, still.length == length {
                return Frame(scene: still.scene, width: width, scale: scale, zoom: zoomAmount)
            }
            let scene = BeltSimulation.still(count: key.count, length: length, seed: key.seed)
            still = (key, length, scene)
            return Frame(scene: scene, width: width, scale: scale, zoom: zoomAmount)
        }

        if self.key != key || simulation == nil {
            simulation = BeltSimulation(count: key.count, length: length, seed: key.seed)
            self.key = key
        }
        simulation!.resize(length: length)
        if mode == .running && elapsed > 0 {
            simulation!.step(dt: elapsed)
            steppedFrames += 1
        }
        return Frame(scene: simulation!.scene, width: width, scale: scale, zoom: zoomAmount)
    }

    /// 다음에 그릴 때 장면을 새로 만든다.
    func reset() {
        simulation = nil
        key = nil
        lastDate = nil
        still = nil
    }
}
