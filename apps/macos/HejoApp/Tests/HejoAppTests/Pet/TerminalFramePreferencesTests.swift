import Foundation
import Testing
@testable import HejoApp

@Suite struct TerminalFramePreferencesTests {
    private let full = CGRect(x: -1350.5, y: 26, width: 1280, height: 768)
    private let light = CGRect(x: 345, y: -810.5, width: 425.5, height: 800)

    @Test func restoresBothFramesAndOnlyDisplayPreferences() throws {
        let (defaults, name, cleanup) = TestDefaults.make("terminal-frames")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        settings.setTerminalFrame(full, for: .full)
        settings.setTerminalFrame(light, for: .light)
        settings.lastTerminalMode = .light
        settings.lightPinned = true

        let reopened = try #require(UserDefaults(suiteName: name))
        let again = PetSettings(defaults: reopened)
        #expect(again.lastTerminalMode == .light)
        #expect(again.lightPinned)
        #expect(again.terminalFrame(for: .full) == full)
        #expect(again.terminalFrame(for: .light) == light)
        #expect(again.terminalSize == full.size)

        let domain = try #require(reopened.persistentDomain(forName: name))
        #expect(Set(domain.keys) == [
            "hejo.pet.lastTerminalMode", "hejo.pet.lightPinned", "hejo.pet.terminalFrame.full",
            "hejo.pet.terminalFrame.light", "hejo.pet.terminalWidth", "hejo.pet.terminalHeight"
        ])
        for key in ["hejo.pet.terminalFrame.full", "hejo.pet.terminalFrame.light"] {
            let values = try #require(domain[key] as? [String: Double])
            #expect(Set(values.keys) == ["x", "y", "width", "height"])
        }
        again.lastTerminalMode = .full
        #expect(again.lastTerminalMode == .full && again.lightPinned)
    }

    @Test func legacySizeDoesNotCreateAPositionOrChangeForLight() {
        let (defaults, _, cleanup) = TestDefaults.make("terminal-legacy")
        defer { cleanup() }
        defaults.set(1120.0, forKey: "hejo.pet.terminalWidth")
        defaults.set(720.0, forKey: "hejo.pet.terminalHeight")
        let settings = PetSettings(defaults: defaults)
        settings.setTerminalFrame(light, for: .light)
        #expect(settings.terminalSize == CGSize(width: 1120, height: 720))
        #expect(settings.terminalFrame(for: .full) == nil)
        settings.setTerminalFrame(full, for: .full)
        #expect(defaults.double(forKey: "hejo.pet.terminalWidth") == 1280)
        #expect(defaults.double(forKey: "hejo.pet.terminalHeight") == 768)
    }

    @Test func damagedPreferencesFallBackIndependently() {
        let (defaults, _, cleanup) = TestDefaults.make("terminal-invalid")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        settings.setTerminalFrame(full, for: .full)
        settings.lastTerminalMode = .light
        settings.lightPinned = true
        let invalid: [[String: Any]] = [
            ["x": 1, "width": 420, "height": 800],
            ["x": true, "y": 0, "width": 420, "height": 800],
            ["x": 1, "y": Double.nan, "width": 420, "height": 800],
            ["x": 1, "y": 2, "width": -420, "height": 800],
            ["x": 1, "y": 2, "width": 420, "height": 16385]
        ]
        for value in invalid {
            defaults.set(value, forKey: "hejo.pet.terminalFrame.light")
            #expect(settings.terminalFrame(for: .light) == nil)
        }
        #expect(settings.terminalFrame(for: .full) == full)
        #expect(settings.lastTerminalMode == .light && settings.lightPinned)
        defaults.set("unknown", forKey: "hejo.pet.lastTerminalMode")
        #expect(settings.lastTerminalMode == .full && settings.lightPinned)
        // UserDefaults는 true와 1을 같은 값으로 보고 기존 Bool을 유지할 수 있다.
        defaults.removeObject(forKey: "hejo.pet.lightPinned")
        defaults.set(1, forKey: "hejo.pet.lightPinned")
        let stored = defaults.object(forKey: "hejo.pet.lightPinned") as? NSNumber
        #expect(stored.map { CFGetTypeID($0) != CFBooleanGetTypeID() } == true)
        #expect(!settings.lightPinned)

        settings.setTerminalFrame(CGRect(x: CGFloat.infinity, y: 0, width: 1100, height: 700), for: .full)
        #expect(settings.terminalFrame(for: .full) == full && settings.terminalSize == full.size)
        defaults.set("invalid", forKey: "hejo.pet.terminalFrame.full")
        #expect(settings.terminalFrame(for: .full) == nil && settings.terminalSize == full.size)
    }
}
