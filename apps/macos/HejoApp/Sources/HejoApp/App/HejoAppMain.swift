// 앱 진입점(공유 파일, 구현 담당만 수정). Dock 아이콘 없는 상주 앱(AC12).
import AppKit

@main
struct HejoAppMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
