import AppKit
import Foundation
import Network
import WebKit
@testable import HejoApp

/// 127.0.0.1의 임의 포트에서 듣고, 들어온 연결과 요청 경로를 센다.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var opened = 0
    private var requested: Set<String> = []

    init(udp: Bool = false) throws {
        let parameters: NWParameters = udp ? .udp : .tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { self.opened += 1 }
            connection.start(queue: .global())
            guard !udp else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ", maxSplits: 2)
                if words.count > 1 { self.lock.withLock { _ = self.requested.insert(String(words[1])) } }
                let answer = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var connections: Int { lock.withLock { opened } }
    var paths: Set<String> { lock.withLock { requested } }

    func stop() { listener.cancel() }
}

/// 화면에 올리지 않지만 보인다고 답하는 창. 웹 보기가 화면 밖이라고 쉬지 않게 한다.
final class PretendVisibleWindow: NSWindow {
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }

    static func holding(_ view: NSView, size: CGSize = CGSize(width: 600, height: 400)) -> PretendVisibleWindow {
        let window = PretendVisibleWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        return window
    }
}

@MainActor
enum WebProbe {
    /// 페이지의 스크립트 공간에서 값을 읽는다.
    static func read(_ web: WKWebView, _ script: String) async -> String? {
        await withCheckedContinuation { done in
            web.evaluateJavaScript(script) { value, _ in done.resume(returning: value.map { "\($0)" }) }
        }
    }

    static func processID(_ web: WKWebView) -> pid_t {
        guard web.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return 0 }
        return pid_t(web.value(forKey: "_webProcessIdentifier") as? Int ?? 0)
    }

    static func networkProcessID(_ web: WKWebView) -> pid_t {
        let store = web.configuration.websiteDataStore
        guard store.responds(to: NSSelectorFromString("_networkProcessIdentifier")) else { return 0 }
        return pid_t(store.value(forKey: "_networkProcessIdentifier") as? Int ?? 0)
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    static func webViews(in view: NSView?) -> [WKWebView] { all(WKWebView.self, in: view) }

    static func all<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        if let found = view as? V { return [found] }
        return view.subviews.flatMap { all(type, in: $0) }
    }
}

/// 보통은 꺼져 있어 대조군에서도 연결이 나지 않는 두 가지(미리 받기, 아이콘)를 시험에서만 켠다.
/// 비공개 이름이라 없으면 켜지 못하고, 그 벡터는 '확인 못 함'으로 남는다.
@MainActor
final class DormantWebFeatures: NSObject {
    private(set) var iconAsked = false

    func turnOn(_ web: WKWebView) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        let preferences = web.configuration.preferences
        if WKPreferences.responds(to: list), preferences.responds(to: set),
           let features = (WKPreferences.self as AnyObject).value(forKey: "_features") as? [NSObject],
           let prefetch = features.first(where: { $0.value(forKey: "key") as? String == "LinkPrefetchEnabled" }) {
            typealias SetEnabled = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
            unsafeBitCast(preferences.method(for: set), to: SetEnabled.self)(preferences, set, true, prefetch)
        }
        if web.responds(to: NSSelectorFromString("_setIconLoadingDelegate:")) { web.setValue(self, forKey: "iconLoadingDelegate") }
    }

    @objc(webView:shouldLoadIconWithParameters:completionHandler:)
    func shouldLoadIcon(
        _ web: WKWebView, parameters: AnyObject, completion: @escaping ((@convention(block) (NSData?) -> Void)?) -> Void
    ) {
        iconAsked = true
        completion { _ in }
    }
}

/// 웹 네트워크 프로세스가 이름을 물은 시각을 시스템 기록에서 읽는다. 시험이 쓰는 이름은 localhost 아래라 기기 밖으로 나가지 않는다.
enum NameLookups {
    static func times(process: pid_t, since: Date) async -> [Date] {
        await Task.detached {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let log = Process(), pipe = Pipe()
            log.executableURL = URL(fileURLWithPath: "/usr/bin/log")
            log.arguments = [
                "show", "--style", "ndjson", "--start", format.string(from: since.addingTimeInterval(-1)), "--predicate",
                "processID == \(process) AND eventMessage CONTAINS \"created for Hostname\"",
            ]
            log.standardOutput = pipe
            log.standardError = FileHandle.nullDevice
            guard (try? log.run()) != nil else { return [] }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            log.waitUntilExit()
            format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
            return output.split(separator: UInt8(ascii: "\n")).compactMap { line in
                let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                return (entry?["timestamp"] as? String).flatMap(format.date(from:))
            }.filter { $0 >= since }
        }.value
    }
}
