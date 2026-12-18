import Testing
@testable import HejoApp

@Test("활성 CPU 수를 기준으로 평균 부하를 판단한다")
func deviceLoadThreshold() {
    #expect(!DeviceResources.isBusy(load: 3.9, processors: 4, thermal: .fair))
    #expect(DeviceResources.isBusy(load: 4, processors: 4, thermal: .nominal))
    #expect(!DeviceResources.isBusy(load: 4, processors: 8, thermal: .nominal))
}

@Test("CPU 부하가 낮아도 심각한 발열이 있으면 작업을 보류한다")
func deviceThermalPressure() {
    #expect(DeviceResources.isBusy(load: 0, processors: 4, thermal: .serious))
    #expect(DeviceResources.isBusy(load: 0, processors: 4, thermal: .critical))
}
