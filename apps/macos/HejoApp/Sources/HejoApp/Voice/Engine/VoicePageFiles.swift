// 통화 페이지(`hejo-voice://app/…`)의 파일. 앱 리소스 `Resources/Voice`에서 정해진 이름만 읽어 준다.
import Foundation
import WebKit

enum VoicePage {
    static let scheme = "hejo-voice"
    static let host = "app"
    static let document = URL(string: "hejo-voice://app/call.html")!

    /// 통화 페이지가 할 수 있는 일. `default-src 'none'`이라 외부 요청·그림·프레임·인라인 스크립트가 모두 막힌다.
    /// 뒤의 두 지시어는 `default-src`를 물려받지 않아 따로 막는다: `base-uri`(상대 주소의 기준 바꾸기), `form-action`(폼 전송).
    /// 마이크·WebRTC·`srcObject` 재생은 CSP가 다루지 않아 허용을 더할 것이 없다.
    static let contentSecurityPolicy = "default-src 'none'; script-src hejo-voice:; base-uri 'none'; form-action 'none'"

    /// 읽어도 되는 주소면 `Voice` 폴더 안의 상대 경로. 이름 규칙에 `%`·`..`·`?`·`#`이 들어갈 자리가 없다.
    static func path(for url: URL) -> String? {
        let prefix = "\(scheme)://\(host)/"
        let address = url.absoluteString
        guard address.hasPrefix(prefix) else { return nil }
        let path = String(address.dropFirst(prefix.count))
        guard path == "call.html" || path.wholeMatch(of: /(?:(?:hermes|shim)\/)?[A-Za-z0-9_\-]+\.js/) != nil else { return nil }
        return path
    }

    static func mimeType(for path: String) -> String {
        path.hasSuffix(".html") ? "text/html" : "text/javascript"
    }
}

/// 통화 페이지 파일을 읽는 곳. 시험은 시험용 문서로 바꿔 끼운다.
struct VoicePageFiles {
    /// `VoicePage.path(for:)`를 통과한 상대 경로만 받는다.
    var read: (String) -> Data?

    /// 배포한 앱에서도 `Bundle.module`이 `Contents/Resources`의 리소스 번들을 찾는다(펫 그림과 같은 방식).
    static var bundled: VoicePageFiles {
        VoicePageFiles { path in
            Bundle.module.url(forResource: "Voice", withExtension: nil).flatMap { read(path, in: $0) }
        }
    }

    static let maxBytes = 2 * 1024 * 1024

    /// `folder` 아래의 보통 파일만 읽는다. 폴더 안의 어느 단계든 심볼릭 링크면 열지 않는다.
    static func read(_ path: String, in folder: URL) -> Data? {
        guard let root = realpath(folder.path, nil) else { return nil }
        defer { free(root) }
        let descriptor = open(String(cString: root) + "/" + path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes else { return nil }
        return try? file.readToEnd() ?? Data()
    }
}

final class VoiceSchemeHandler: NSObject, WKURLSchemeHandler {
    private let files: VoicePageFiles

    init(files: VoicePageFiles) { self.files = files }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, task.request.httpMethod ?? "GET" == "GET",
              let path = VoicePage.path(for: url), let body = files.read(path),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                  "Content-Type": VoicePage.mimeType(for: path) + "; charset=utf-8",
                  "Content-Length": String(body.count),
                  "Content-Security-Policy": VoicePage.contentSecurityPolicy,
                  "X-Content-Type-Options": "nosniff",
                  "Cache-Control": "no-store",
              ])
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    /// `start`가 그 자리에서 끝나므로 멈출 일이 없다.
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
