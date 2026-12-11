// 손님을 태우는 버스(시안의 `busSvg`). 저녁에는 전조등을 켜고 창에 불이 들어온다.
import SwiftUI

enum RunwayBusArt {
    static func record(_ bus: RunwayBus, night: Bool, time t: Double, into r: inout RunwayRecorder) {
        let bob = bus.moving ? CGFloat(sin(t * 18)) * 0.25 : 0
        let local = RunwayRecorder.chain(
            RunwayRecorder.translate(bus.position.x, bus.position.y + bob),
            RunwayRecorder.scale(bus.facing < 0 ? -1 : 1, 1))
        r.group(opacity: bus.opacity) { r in
            r.with(local) { r in
                r.fill(.runwayEllipse(0, 1, 23, 2.6), 0x000000, 0.35)
                if night {
                    r.tagged(.headlight) { r in
                        r.fill("M20,-6 L84,-17 L84,5 Z", 0xFFF1B0, 0.13)
                        r.fill("M20,-6 L62,-11 L62,2 Z", 0xFFF7D6, 0.16)
                    }
                }
                r.fill(.runwayRect(-21, -17, 42, 15, r: 3.2), 0xE9EEF6)
                r.fill("M-21,-8 H21 V-5.2 Q21,-2 17.8,-2 H-17.8 Q-21,-2 -21,-5.2 Z", 0x3B7BE0)
                for i in 0..<5 {
                    r.fill(.runwayRect(-18.5 + CGFloat(i) * 7.3, -15, 5.8, 5.2, r: 1), night ? 0xFFE7A3 : 0x22304F)
                }
                r.fill(.runwayRect(16.6, -15, 3.2, 6.2, r: 1), night ? 0xFFF1C4 : 0x22304F)
                r.fill(.runwayRect(9.6, -9, 4.2, 7, r: 0.6), bus.doorOpen ? 0x1D4B45 : 0xC9D3E2)
                for x in [CGFloat(-12), 12] {
                    r.fill(.runwayCircle(x, -1.5, 3), 0x1B1F2A)
                    r.fill(.runwayCircle(x, -1.5, 1.1), 0x8D99AD)
                }
                r.fill(.runwayCircle(20.4, -5.6, 1.25), night ? 0xFFF7D6 : 0xC9D3E2)
                r.fill(.runwayRect(-21.3, -7, 1.3, 2.6, r: 0.5), night ? 0xFF5A4E : 0xB3413A)
            }
        }
    }
}
