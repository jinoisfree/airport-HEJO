import Foundation
import Testing
@testable import HejoApp

@Suite struct LightWindowLayoutTests {
    private let main = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
                                      visibleFrame: CGRect(x: 0, y: 40, width: 1600, height: 920))
    private let right = ScreenGeometry(frame: CGRect(x: 1600, y: 0, width: 2000, height: 1200),
                                       visibleFrame: CGRect(x: 1600, y: 40, width: 2000, height: 1120))
    private let fullSize = CGSize(width: 1320, height: 760)

    @Test func firstOpenUsesPetScreenForLightAndPetPlacementOnlyForFull() throws {
        let dock = CGRect(x: 1700, y: 100, width: 1320, height: 760)
        var calls = 0
        func layout(_ mode: TerminalMode, saved: CGRect? = nil) -> LightWindowLayout? {
            LightWindowLayout(mode: mode, saved: saved, preferredScreen: right.visibleFrame, screens: [main, right],
                              fullSize: fullSize) { size, _ in
                #expect(size == fullSize)
                calls += 1
                return dock
            }
        }
        let light = try #require(layout(.light))
        #expect(light.frame == CGRect(x: 2390, y: 200, width: 420, height: 800))
        #expect(light.minimum == CGSize(width: 380, height: 600))
        let savedFull = CGRect(x: 20, y: 100, width: 1350, height: 800)
        let savedLight = CGRect(x: 700, y: 90, width: 460, height: 650)
        #expect(layout(.full, saved: savedFull)?.frame == savedFull)
        #expect(layout(.light, saved: savedLight)?.frame == savedLight)
        #expect(calls == 0)
        #expect(layout(.full)?.frame == dock)
        #expect(calls == 1)
        let noPet = LightWindowLayout(mode: .full, saved: nil, preferredScreen: nil, screens: [main], fullSize: fullSize)
        #expect(noPet?.frame == CGRect(x: 140, y: 120, width: 1320, height: 760))
    }

    @Test func lostDisplayUsesNearestAndReconnectionUsesSavedPosition() {
        let far = ScreenGeometry(frame: CGRect(x: 3600, y: 0, width: 1600, height: 1000),
                                 visibleFrame: CGRect(x: 3600, y: 40, width: 1600, height: 920))
        for mode in [TerminalMode.full, .light] {
            let size = mode == .full ? fullSize : CGSize(width: 420, height: 800)
            let saved = CGRect(origin: CGPoint(x: 3700, y: 80), size: size)
            func frame(_ screens: [ScreenGeometry]) -> CGRect? {
                LightWindowLayout(mode: mode, saved: saved, preferredScreen: main.visibleFrame,
                                  screens: screens, fullSize: fullSize)?.frame
            }
            #expect(frame([main, right, far]) == saved)
            #expect(frame([main, right]) == CGRect(origin: CGPoint(x: 3600 - size.width, y: 80), size: size))
            #expect(frame([]) == nil)
            #expect(frame([main, right, far]) == saved)
        }
    }

    @Test func lightFitsTinyScreenAndRejectsUnusableGeometry() {
        let tiny = CGRect(x: -320, y: 50, width: 320, height: 550)
        let screen = ScreenGeometry(frame: tiny, visibleFrame: tiny)
        let layout = LightWindowLayout(mode: .light, saved: nil, preferredScreen: nil, screens: [screen], fullSize: fullSize)
        #expect(layout?.frame == tiny)
        #expect(layout?.minimum == tiny.size)
        let invalid = ScreenGeometry(frame: .zero, visibleFrame: .zero)
        #expect(LightWindowLayout(mode: .light, saved: nil, preferredScreen: nil, screens: [invalid], fullSize: fullSize) == nil)
        #expect(LightWindowLayout(mode: .full, saved: nil, preferredScreen: nil, screens: [main],
                                  fullSize: fullSize, dock: { _, _ in .null }) == nil)
    }
}
