// 강도의 덧그림(시안의 `robberSvg`): 사람 그림 뒤에 자루, 앞에 까만 복면·모자·총.
// 사람 그림과 같은 자리·좌우·크기 변환 안에서 그린다(발밑 가운데가 원점).
import SwiftUI

enum RunwayRobberArt {
    /// 사람 그림과 같은 변환: 발밑으로 옮기고, 왼쪽을 보면 좌우를 뒤집고, 크기를 곱한다.
    static func transform(_ figure: RunwayFigure) -> CGAffineTransform {
        let size = figure.pose.size
        return RunwayRecorder.chain(
            RunwayRecorder.translate(figure.foot.x, figure.foot.y),
            RunwayRecorder.scale(figure.pose.flip ? -size : size, size))
    }

    /// 사람 그림보다 먼저(등 뒤의 자루).
    static func behind(_ gear: RobberGear, figure: RunwayFigure, into r: inout RunwayRecorder) {
        guard gear.sack else { return }
        r.with(transform(figure)) { r in
            r.fill("M-1.6,-11.2 Q-5.2,-12.6 -5.6,-8.6 Q-5.4,-5.6 -2.6,-6 Q-1,-7.6 -1.6,-11.2 Z", 0xB98A55)
            r.stroke("M-1.9,-11 L-.9,-11.9", 0x8A6238, width: 0.5, cap: .round)
        }
    }

    /// 사람 그림 위에(복면·모자·총). 총을 든 팔을 올리면 총이 조금 위로 간다.
    static func front(_ gear: RobberGear, figure: RunwayFigure, into r: inout RunwayRecorder) {
        r.with(transform(figure)) { r in
            r.fill(.runwayEllipse(0.35, -13.25, 1.16, 1.32), 0x12141B)
            r.fill("M-.2,-13.55 h1.5 v.55 h-1.5 Z", figure.look.skin)
            r.fill(.runwayCircle(0.2, -13.28, 0.14), 0x12141B)
            r.fill(.runwayCircle(0.95, -13.28, 0.14), 0x12141B)
            if gear.cap {
                r.fill("M-.75,-14 Q-.7,-14.9 .35,-14.9 Q1.4,-14.9 1.45,-14 Z", 0x1F2937)
                r.fill("M.6,-14.05 L2.3,-13.85 L1.45,-13.7 Z", 0x1F2937)
            }
            let gx: CGFloat = gear.armUp ? 3.0 : 2.5
            let gy: CGFloat = gear.armUp ? -10.4 : -9.4
            var gun = Path()
            gun.move(to: CGPoint(x: gx - 0.2, y: gy))
            gun.addLine(to: CGPoint(x: gx - 0.2, y: gy - 1.5))
            gun.addLine(to: CGPoint(x: gx + 1.5, y: gy - 1.5))
            gun.addLine(to: CGPoint(x: gx + 1.5, y: gy - 0.9))
            gun.addLine(to: CGPoint(x: gx + 0.4, y: gy - 0.9))
            gun.addLine(to: CGPoint(x: gx + 0.4, y: gy))
            gun.closeSubpath()
            r.fill(gun, 0x0B0D14)
        }
    }
}
