// swift-tools-version: 6.1
import Foundation
import PackageDescription

// HejoCore와 마찬가지로 Command Line Tools만 있는 맥에서도 시험 매크로를 찾게 한다.
let plugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testingFlags: [SwiftSetting] = FileManager.default.fileExists(atPath: plugins + "/libTestingMacros.dylib")
    ? [.unsafeFlags(["-plugin-path", plugins])] : []

let package = Package(
    name: "HejoScreenPreview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ScreenPreview"),
        .executableTarget(name: "HejoScreenPreview", dependencies: ["ScreenPreview"]),
        .testTarget(name: "ScreenPreviewTests", dependencies: ["ScreenPreview"], swiftSettings: testingFlags),
    ]
)
