// 경찰 차량(특공대 SUV·순찰차, 시안의 `copCarSvg`)과 노란 스쿨버스(`schoolBusSvg`). 모두 땅(+3)에 선다.
// 저녁에는 전조등과 경광등 빛이 퍼지고 창에 불이 들어온다.
import SwiftUI

enum RunwayVehicleArt {
    private static let red: UInt32 = 0xFF4E4E
    private static let blue: UInt32 = 0x4E8BFF

    static func record(_ vehicle: RunwayVehicle, night: Bool, time t: Double, into r: inout RunwayRecorder) {
        switch vehicle.kind {
        case .swatSUV: police(vehicle, suv: true, night: night, time: t, into: &r)
        case .patrolCar: police(vehicle, suv: false, night: night, time: t, into: &r)
        case .schoolBus: schoolBus(vehicle, night: night, time: t, into: &r)
        }
    }

    private static func police(
        _ v: RunwayVehicle, suv: Bool, night n: Bool, time t: Double, into r: inout RunwayRecorder
    ) {
        let fl = v.sirenPhase
        let bob = v.moving ? CGFloat(sin(t * 20 + Double(v.x)) * 0.3) : 0
        r.group(opacity: v.opacity) { r in
            r.with(RunwayRecorder.translate(v.x, RunwayMetrics.ground + 3 + bob)) { r in
                r.fill(.runwayEllipse(0, 1, suv ? 22 : 19, 2.4), 0x000000, 0.35)
                if suv {
                    if n {
                        r.tagged(.headlight) { r in r.fill("M21,-7 L78,-17 L78,4 Z", 0xFFF1B0, 0.13) }
                        r.fill(.runwayCircle(-2, -20.5, 13), fl ? red : blue, 0.17)
                    }
                    r.fill("M-20,-2 V-16 Q-20,-18.5 -17,-18.5 H7 L13,-12.5 L19.5,-11.5 Q21.5,-11 21.5,-8.5 V-2 Z", 0x24345C)
                    r.fill("M-20,-8.2 H21.5 V-6 H-20 Z", 0xF4F7FB)
                    r.fill(
                        "M-17,-17 H-9 V-11.5 H-17 Z M-7.5,-17 H-.5 V-11.5 H-7.5 Z M1,-17 H6.4 L11.4,-11.5 H1 Z",
                        n ? 0xFFE7A3 : 0x0F1830)
                    r.text("SWAT", x: -5, y: -3, size: 3, weight: .heavy, face: .helvetica, color: 0xF4F7FB, centered: true)
                    r.fill(.runwayRect(-9, -21, 5.5, 2.4, r: 0.7), fl ? red : 0x7A2A2A)
                    r.fill(.runwayRect(-3.2, -21, 5.5, 2.4, r: 0.7), fl ? 0x24407F : blue)
                    r.stroke("M21.5,-9 h2 v6.5 h-2", 0x8D99AD, width: 1.1)
                    for x in [CGFloat(-12), 13] {
                        r.fill(.runwayCircle(x, -1.5, 3.5), 0x1B1F2A)
                        r.fill(.runwayCircle(x, -1.5, 1.3), 0x8D99AD)
                    }
                    r.fill(.runwayCircle(20.8, -9, 1.2), n ? 0xFFF7D6 : 0xC9D3E2)
                } else {
                    if n {
                        r.tagged(.headlight) { r in r.fill("M17,-5 L70,-13 L70,4 Z", 0xFFF1B0, 0.13) }
                        r.fill(.runwayCircle(-1, -15.5, 11), fl ? red : blue, 0.16)
                    }
                    r.fill(
                        "M-17,-2 V-7 Q-17,-9 -14,-9.2 L-8,-9.6 L-4.5,-14 H6.5 L11,-9.4 L16,-8.6 Q18,-8.2 18,-6 V-2 Z", 0xF4F7FB)
                    r.fill("M-17,-5.6 H18 V-2 H-17 Z", 0x2B5FC0)
                    r.fill("M-3.6,-13 H1 V-9.6 H-6.4 Z M2.4,-13 H6 L9.4,-9.6 H2.4 Z", n ? 0xFFE7A3 : 0x22304F)
                    r.fill(.runwayRect(-4.5, -16, 3.6, 2, r: 0.6), fl ? red : 0x7A2A2A)
                    r.fill(.runwayRect(-0.7, -16, 3.6, 2, r: 0.6), fl ? 0x24407F : blue)
                    for x in [CGFloat(-10.5), 11] {
                        r.fill(.runwayCircle(x, -1.5, 2.9), 0x1B1F2A)
                        r.fill(.runwayCircle(x, -1.5, 1), 0x8D99AD)
                    }
                    r.fill(.runwayCircle(17.3, -6.6, 1.1), n ? 0xFFF7D6 : 0xC9D3E2)
                }
            }
        }
    }

    private static func schoolBus(_ v: RunwayVehicle, night n: Bool, time t: Double, into r: inout RunwayRecorder) {
        let bob = v.moving ? CGFloat(sin(t * 19) * 0.3) : 0
        let glass: UInt32 = n ? 0x9CC4F5 : 0x3F7FD0
        r.group(opacity: v.opacity) { r in
            r.with(RunwayRecorder.translate(v.x, RunwayMetrics.ground + 3 + bob)) { r in
                r.fill(.runwayEllipse(0, 1, 31, 2.8), 0x000000, 0.35)
                if n {
                    r.tagged(.headlight) { r in r.fill("M29,-6 L88,-17 L88,5 Z", 0xFFF1B0, 0.13) }
                }
                r.fill("M-28,-3 V-22 Q-28,-25 -25,-25 H12 Q15,-25 15.6,-22.5 L17,-14.5 H26 Q29,-14.5 29,-11.5 V-3 Z", 0xF5C12E)
                r.fill("M-28,-6 H29 V-3 H-28 Z", 0x9C7A45)
                r.stroke("M-25,-15.2 H15 M-25,-9.2 H17", 0x5B4A1C, width: 0.8)
                for i in 0..<4 { r.fill(.runwayRect(-24.5 + CGFloat(i) * 8, -23, 6.6, 5.6, r: 0.9), glass) }
                r.fill(.runwayRect(8.6, -23, 5.4, 15, r: 0.9), 0xD9A21C)
                r.fill(.runwayRect(9.5, -22, 3.6, 6), glass)
                r.fill(.runwayRect(9.5, -15, 3.6, 6), glass)
                r.fill(.runwayRect(16.6, -21.5, 2.6, 5.4, r: 0.6), glass)
                r.text(
                    "SCHOOL BUS", x: -9, y: -10.3, size: 3.3, weight: .heavy, face: .helvetica, color: 0x4A3B12,
                    centered: true)
                for x in [CGFloat(-18), 19] {
                    r.fill(.runwayCircle(x, -2, 4), 0x2A2D36)
                    r.fill(.runwayCircle(x, -2, 2), 0xB9BEC8)
                }
                r.fill(.runwayRect(-29.2, -13, 1.5, 3.4, r: 0.5), 0xE5484D)
                r.fill(.runwayRect(28, -12.5, 1.5, 3, r: 0.5), n ? 0xFFF7D6 : 0xF1EDE2)
            }
        }
    }
}
