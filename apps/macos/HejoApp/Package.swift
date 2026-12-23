// swift-tools-version: 6.0
// HejoApp: 터미널 화면·창·펫(UI와 화면 로직). 통신·인증·페이지 로더는 HejoCore만 쓴다.
import Foundation
import PackageDescription

/// Command Line Tools만 있는 환경에서 `swift test`가 간헐적으로
/// "plugin for module 'TestingMacros' not found"로 실패하는 문제를 막기 위해
/// 툴체인의 testing 플러그인 경로를 시험 타깃에 명시한다(HejoCore/Package.swift와 같은 방식).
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
    name: "HejoApp",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../HejoCore"),
    ],
    targets: [
        .target(name: "StudioIPC", path: "Sources/HejoApp/Studio/Shared/IPC"),
        .target(name: "StudioIsolation", dependencies: ["StudioIPC"], path: "Sources/HejoApp/Studio/Isolation"),
        .executableTarget(name: "HejoStudioHelper", dependencies: ["StudioIsolation", "StudioIPC"],
                          path: "Sources/HejoApp/Studio/Shared/Helper"),
        .executableTarget(
            name: "HejoApp",
            dependencies: ["StudioIPC", .product(name: "HejoCore", package: "HejoCore")],
            exclude: ["Studio/Isolation", "Studio/Shared/Helper", "Studio/Shared/IPC"],
            resources: [.copy("Resources/Pet"), .copy("Resources/Skills"), .copy("Resources/Voice")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "HejoAppTests",
            dependencies: ["HejoApp", "StudioIPC", "StudioIsolation", .product(name: "HejoCore", package: "HejoCore")],
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(testingPluginFlags())]
        ),
    ]
)
