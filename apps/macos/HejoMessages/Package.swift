// swift-tools-version: 6.1
// HejoMessages: 문자(메시지 앱)를 읽고 보내는 도우미. HEJO 웹앱 서비스가 유닉스 소켓으로만 부른다.
import Foundation
import PackageDescription

/// HejoCore/Package.swift와 같은 이유로 둔다: Command Line Tools만 있는 환경에서 `swift test`가
/// 시험 매크로 플러그인을 찾지 못해 실패하는 것을 막는다.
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
    name: "HejoMessages",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HejoMessages", targets: ["HejoMessages"]),
    ],
    dependencies: [
        // 태그 v0.22.3. 올릴 때는 이 해시와 Package.resolved를 함께 바꾼다.
        .package(url: "https://github.com/steipete/imsg", revision: "44083727c6179bd30695b5180ea09c42aec21117"),
    ],
    targets: [
        .target(
            name: "HejoMessagesKit",
            dependencies: [
                .product(name: "IMsgCore", package: "imsg"),
                .product(name: "IMsgRPC", package: "imsg"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "HejoMessages",
            dependencies: ["HejoMessagesKit"],
            swiftSettings: [.swiftLanguageMode(.v6)],
            // 메시지 앱을 제어하겠다는 macOS 허락 창은 실행 파일 안의 Info.plist에 설명이 있어야 뜬다.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", Context.packageDirectory + "/Info.plist",
                ]),
            ]
        ),
        .testTarget(
            name: "HejoMessagesTests",
            dependencies: ["HejoMessagesKit"],
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(testingPluginFlags())]
        ),
    ]
)
