// swift-tools-version: 6.0
// HejoCore: Hermes 연결·인증·HTTP·SSE·페이지 로더. UI 코드와 외부 의존이 없다.
import Foundation
import PackageDescription

/// Command Line Tools만 설치된 환경에서 `swift test`가 간헐적으로
/// "plugin for module 'TestingMacros' not found"로 컴파일에 실패하는 문제(빌드 시스템이 Swift Testing
/// 매크로 플러그인 경로를 빠뜨림)를 막기 위해, 툴체인의 testing 플러그인 경로를 시험 타깃에 명시한다.
/// 경로는 PATH의 `swift` 옆 툴체인에서 찾고, 못 찾으면 아무 플래그도 더하지 않는다.
func testingPluginFlags() -> [String] {
    let fileManager = FileManager.default
    let environment = ProcessInfo.processInfo.environment
    var candidates: [String] = []
    for directory in (environment["PATH"] ?? "").split(separator: ":") {
        let toolchainUsr = URL(fileURLWithPath: String(directory)).deletingLastPathComponent()
        candidates.append(toolchainUsr.appendingPathComponent("lib/swift/host/plugins/testing").path)
    }
    if let developerDir = environment["DEVELOPER_DIR"] {
        candidates.append(developerDir + "/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing")
    }
    candidates.append("/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing")
    for path in candidates where fileManager.fileExists(atPath: path + "/libTestingMacros.dylib") {
        return ["-plugin-path", path]
    }
    return []
}

let package = Package(
    name: "HejoCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HejoCore", targets: ["HejoCore"]),
    ],
    targets: [
        .target(
            name: "HejoCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HejoCoreTests",
            dependencies: ["HejoCore"],
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(testingPluginFlags())]
        ),
    ]
)
