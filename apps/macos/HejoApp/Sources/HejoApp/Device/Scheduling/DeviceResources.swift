import Darwin
import Foundation

enum DeviceResources {
    static var busy: Bool {
        let process = ProcessInfo.processInfo
        var load = 0.0
        guard getloadavg(&load, 1) == 1 else { return true }
        return isBusy(load: load, processors: process.activeProcessorCount, thermal: process.thermalState)
    }

    // 최근 1분 평균 부하가 활성 CPU 수에 도달하거나 열 제한이 심하면 새 작업을 보류한다.
    static func isBusy(load: Double, processors: Int, thermal: ProcessInfo.ThermalState) -> Bool {
        switch thermal {
        case .nominal, .fair:
            return load >= Double(processors)
        case .serious, .critical:
            return true
        @unknown default:
            return true
        }
    }
}
