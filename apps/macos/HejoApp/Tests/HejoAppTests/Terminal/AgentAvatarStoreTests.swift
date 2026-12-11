// 직원 사진 저장소와 아바타 뷰. 가짜 서버(메모리)와 코드로 만든 PNG만 쓴다(그림 파일 없음, 네트워크 없음).
import AppKit
import Foundation
import HejoCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import HejoApp

/// 코드로 만드는 시험용 PNG.
enum AvatarSamplePNG {
    /// `width`×`height` 한 색 PNG.
    static func solid(_ width: Int, _ height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return encode(context.makeImage()!, type: UTType.png)
    }

    static func encode(_ image: CGImage, type: UTType) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static let red = solid(64, 64, red: 1, green: 0, blue: 0)
    static let blue = solid(64, 64, red: 0, green: 0, blue: 1)
}

/// 정해 둔 답을 돌려주고 요청 수를 세는 가짜 서버. `hold`가 켜진 동안 사진 응답을 붙잡아 둔다.
final class FakeAvatarSource: AgentAvatarSource, @unchecked Sendable {
    enum Reply { case png(Data), noPicture, failure }

    private let lock = NSLock()
    private var agentList: [AgentSummary]
    private var replies: [String: Reply]
    private var listCalls = 0
    private var pictureCalls: [String: Int] = [:]
    private let gate: MockGate?

    init(agents: [AgentSummary], replies: [String: Reply], gate: MockGate? = nil) {
        agentList = agents
        self.replies = replies
        self.gate = gate
    }

    var listCount: Int { lock.withLock { listCalls } }
    func pictureCount(_ profile: String) -> Int { lock.withLock { pictureCalls[profile] ?? 0 } }
    func setReply(_ reply: Reply, for profile: String) { lock.withLock { replies[profile] = reply } }

    func agents() async throws -> [AgentSummary] {
        lock.withLock {
            listCalls += 1
            return agentList
        }
    }

    func agentAvatar(profile: String) async throws -> AgentAvatar {
        let reply = lock.withLock {
            pictureCalls[profile, default: 0] += 1
            return replies[profile]
        }
        if let gate { await gate.wait() }
        switch reply {
        case .png(let data)?: return .png(data)
        case .noPicture?, nil: return .noPicture
        case .failure?: throw HejoError.internalError(ServerMessage(code: "internal_error"))
        }
    }
}

private func agent(_ profile: String, _ version: String?) -> AgentSummary {
    AgentSummary(profile: profile, displayName: profile.capitalized, avatarVersion: version)
}

/// 그림 가운데 화소의 (r, g, b).
private func centerColor(_ image: CGImage) -> (Int, Int, Int) {
    let pixels = RunwayPixels(image)!
    let (r, g, b, _) = pixels.rgba(image.width / 2, image.height / 2)
    return (r, g, b)
}

@MainActor
@Suite("직원 사진 저장소")
struct AgentAvatarStoreTests {
    @Test("같은 (프로필, 판)을 동시에 여러 번 물어도 목록·사진 요청은 한 번이다")
    func oneRequestPerKeyUnderConcurrentAsks() async throws {
        let gate = MockGate()
        let source = FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(AvatarSamplePNG.red)], gate: gate)
        let store = AgentAvatarStore()
        store.connect(source)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { await store.load("atlas") } }
            group.addTask {
                while source.pictureCount("atlas") == 0 { await Task.yield() }
                try? await Task.sleep(for: .milliseconds(30))
                gate.open()
            }
        }
        #expect(source.listCount == 1)
        #expect(source.pictureCount("atlas") == 1)
        let image = try #require(store.image(for: "atlas"))
        #expect(centerColor(image).0 > 200)
        await store.load("atlas")
        #expect(source.pictureCount("atlas") == 1, "이미 있는 사진은 다시 묻지 않는다")
    }

    @Test("판이 바뀌면 예전 그림을 버리고 새로 한 번 읽어 바꾼다, 같은 판이면 다시 묻지 않는다")
    func versionChangeReplacesImage() async throws {
        let source = FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(AvatarSamplePNG.red)])
        let store = AgentAvatarStore()
        store.connect(source)
        await store.load("atlas")
        #expect(try centerColor(#require(store.image(for: "atlas"))).0 > 200)
        let firstID = store.loadID(for: "atlas")

        store.update([agent("atlas", "v1")])
        await store.load("atlas")
        #expect(source.pictureCount("atlas") == 1)

        source.setReply(.png(AvatarSamplePNG.blue), for: "atlas")
        store.update([agent("atlas", "v2")])
        #expect(store.image(for: "atlas") == nil, "예전 판의 그림은 남기지 않는다")
        #expect(store.loadID(for: "atlas") != firstID, "판이 바뀌면 화면의 읽기 id가 바뀐다")
        await store.load("atlas")
        #expect(source.pictureCount("atlas") == 2)
        let (r, _, b) = try centerColor(#require(store.image(for: "atlas")))
        #expect(b > 200 && r < 50)

        store.update([agent("atlas", nil)])
        #expect(store.image(for: "atlas") == nil, "사진을 지운 직원은 첫 글자로 돌아간다")
        await store.load("atlas")
        #expect(source.pictureCount("atlas") == 2)
    }

    @Test("사진 없음(404)·실패는 그 판에 대해 기억해 다시 묻지 않고, 판이 바뀌면 다시 묻는다")
    func missingAndFailedAreRememberedPerVersion() async {
        let source = FakeAvatarSource(
            agents: [agent("atlas", "v1"), agent("mira", "v1")], replies: ["atlas": .noPicture, "mira": .failure])
        let store = AgentAvatarStore()
        store.connect(source)
        for _ in 0..<3 {
            await store.load("atlas")
            await store.load("mira")
        }
        #expect(source.pictureCount("atlas") == 1 && source.pictureCount("mira") == 1)
        #expect(store.image(for: "atlas") == nil && store.image(for: "mira") == nil)

        source.setReply(.png(AvatarSamplePNG.red), for: "mira")
        store.update([agent("atlas", "v1"), agent("mira", "v2")])
        await store.load("atlas")
        await store.load("mira")
        #expect(source.pictureCount("atlas") == 1)
        #expect(source.pictureCount("mira") == 2)
        #expect(store.image(for: "mira") != nil)
    }

    @Test("판이 없는 직원(사진 없음)·목록에 없는 직원은 사진을 묻지 않는다")
    func noVersionNoRequest() async {
        let source = FakeAvatarSource(agents: [agent("atlas", nil)], replies: ["atlas": .png(AvatarSamplePNG.red)])
        let store = AgentAvatarStore()
        store.connect(source)
        await store.load("atlas")
        await store.load("ghost")
        #expect(source.listCount == 1)
        #expect(source.pictureCount("atlas") == 0 && source.pictureCount("ghost") == 0)
    }

    @Test("연결을 끊거나 바꾸면 모두 버리고, 그 전에 시작한 읽기의 결과는 새 연결에 섞이지 않는다")
    func resetDropsEverything() async throws {
        let first = FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(AvatarSamplePNG.red)])
        let store = AgentAvatarStore()
        store.connect(first)
        await store.load("atlas")
        #expect(store.image(for: "atlas") != nil)
        let connectedID = store.loadID(for: "atlas")

        store.reset()
        #expect(store.image(for: "atlas") == nil)
        #expect(store.loadID(for: "atlas") != connectedID)
        await store.load("atlas")
        #expect(first.listCount == 1 && first.pictureCount("atlas") == 1, "연결이 없으면 묻지 않는다")

        // 앞 서버의 읽기가 붙잡힌 채 서버가 바뀐다.
        let gate = MockGate()
        let slow = FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(AvatarSamplePNG.red)], gate: gate)
        store.connect(slow)
        let pending = Task { await store.load("atlas") }
        while slow.pictureCount("atlas") == 0 { await Task.yield() }
        let second = FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(AvatarSamplePNG.blue)])
        store.connect(second)
        gate.open()
        await pending.value
        #expect(store.image(for: "atlas") == nil, "앞 연결의 결과는 버린다")

        await store.load("atlas")
        #expect(second.listCount == 1 && second.pictureCount("atlas") == 1, "새 연결에서는 같은 판도 다시 읽는다")
        let (r, _, b) = try centerColor(#require(store.image(for: "atlas")))
        #expect(b > 200 && r < 50)
    }

    @Test("1 MiB를 넘는 바이트·PNG가 아닌 바이트·풀리지 않는 바이트·너무 큰 원본은 받지 않고 실패로 기억한다")
    func rejectsOversizedAndUndecodable() async {
        let oversized = AvatarSamplePNG.red + Data(count: AgentAvatarStore.maxBytes)
        #expect(AgentAvatarStore.decode(oversized) == nil)
        #expect(AgentAvatarStore.decode(Data()) == nil)
        #expect(AgentAvatarStore.decode(Data("not a picture".utf8)) == nil)
        #expect(AgentAvatarStore.decode(AvatarSamplePNG.red.prefix(40)) == nil, "잘린 PNG")
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        #expect(AgentAvatarStore.decode(AvatarSamplePNG.encode(context.makeImage()!, type: .jpeg)) == nil, "PNG만 받는다")
        let huge = AvatarSamplePNG.solid(AgentAvatarStore.maxSourcePixels + 1, 1, red: 0, green: 1, blue: 0)
        #expect(huge.count <= AgentAvatarStore.maxBytes)
        #expect(AgentAvatarStore.decode(huge) == nil)

        let source = FakeAvatarSource(
            agents: [agent("atlas", "v1"), agent("mira", "v1")],
            replies: ["atlas": .png(oversized), "mira": .png(Data("not a picture".utf8))])
        let store = AgentAvatarStore()
        store.connect(source)
        for _ in 0..<2 {
            await store.load("atlas")
            await store.load("mira")
        }
        #expect(store.image(for: "atlas") == nil && store.image(for: "mira") == nil)
        #expect(source.pictureCount("atlas") == 1 && source.pictureCount("mira") == 1)
    }

    @Test("큰 사진은 가장 큰 아바타의 2배 화소로 줄여 두고(비율 유지), 작은 사진은 키우지 않는다")
    func downscalesToLargestAvatar() throws {
        #expect(AgentAvatarStore.maxPixelSide == Int(AvatarPalette.largestSize * 2))
        let big = try #require(AgentAvatarStore.decode(AvatarSamplePNG.solid(1200, 600, red: 1, green: 0, blue: 0)))
        #expect(big.width == AgentAvatarStore.maxPixelSide)
        #expect(abs(big.height - AgentAvatarStore.maxPixelSide / 2) <= 1)
        let small = try #require(AgentAvatarStore.decode(AvatarSamplePNG.solid(20, 20, red: 1, green: 0, blue: 0)))
        #expect(small.width == 20 && small.height == 20)
    }

    @Test("화면이 그리는 아바타 크기(글자로 적힌 값)는 모두 largestSize 이하다")
    func everyAvatarFitsTheBound() throws {
        let views = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal")
        let files = try #require(FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil))
        var sizes: [Double] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let pattern = /AvatarView\([^)]*size: ([0-9.]+)\)/
            for match in text.matches(of: pattern) { sizes.append(Double(match.output.1)!) }
        }
        #expect(!sizes.isEmpty)
        #expect(sizes.allSatisfy { $0 <= Double(AvatarPalette.largestSize) }, "\(sizes)")
        #expect(Double(BoardingPassMetrics.avatarSize) <= Double(AvatarPalette.largestSize))
    }
}

@MainActor
@Suite("아바타 뷰: 사진이 있으면 사진, 없으면 첫 글자")
struct AvatarViewPictureTests {
    private func render(_ store: AgentAvatarStore?, size: CGFloat = 28) -> RunwayPixels? {
        let view = AvatarView(profile: "atlas", name: "Atlas", size: size).environment(\.agentAvatars, store)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage.flatMap(RunwayPixels.init)
    }

    private func loadedStore(_ png: Data) async -> AgentAvatarStore {
        let store = AgentAvatarStore()
        store.connect(FakeAvatarSource(agents: [agent("atlas", "v1")], replies: ["atlas": .png(png)]))
        await store.load("atlas")
        return store
    }

    @Test("사진이 있으면 원 안에 사진을, 없으면 직원 색 동그라미를 같은 크기로 그린다")
    func showsPictureOrInitial() async throws {
        let withPicture = try #require(render(await loadedStore(AvatarSamplePNG.blue)))
        let initialOnly = try #require(render(nil))
        let noPicture = try #require(render(await loadedStore(Data("broken".utf8))))
        #expect(withPicture.width == 56 && withPicture.height == 56)
        #expect(initialOnly.width == withPicture.width && initialOnly.height == withPicture.height, "사진이 와도 크기는 그대로")

        // 글자를 피한 왼쪽 가운데 점(원 안).
        let (pr, pg, pb, _) = withPicture.rgba(14, 28)
        #expect(pb > 200 && pr < 40 && pg < 40, "사진(파랑)")
        let hex = AvatarPalette.hex(for: "atlas")
        let expected = (Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
        for pixels in [initialOnly, noPicture] {
            let (r, g, b, _) = pixels.rgba(14, 28)
            #expect(abs(r - expected.0) <= 12 && abs(g - expected.1) <= 12 && abs(b - expected.2) <= 12, "직원 색 동그라미")
        }
        // 모서리는 원 밖이라 비어 있다(사진도 원으로 잘린다).
        #expect(withPicture.alpha(1, 1) < 10 && initialOnly.alpha(1, 1) < 10)
        // 사진 위에는 첫 글자가 보이지 않는다: 가운데도 파랑이다.
        let (cr, _, cb, _) = withPicture.rgba(28, 28)
        #expect(cb > 200 && cr < 40)
    }

    @Test("사진이 와도 아바타의 자연 크기는 바뀌지 않는다")
    func noLayoutShift() async {
        let store = await loadedStore(AvatarSamplePNG.solid(300, 120, red: 1, green: 0, blue: 0))
        for size: CGFloat in [14, 18, 22, 28] {
            let plain = NSHostingView(rootView: AvatarView(profile: "atlas", name: "Atlas", size: size)).fittingSize
            let pictured = NSHostingView(
                rootView: AvatarView(profile: "atlas", name: "Atlas", size: size).environment(\.agentAvatars, store)
            ).fittingSize
            #expect(plain == CGSize(width: size, height: size))
            #expect(pictured == plain)
        }
    }
}

@MainActor
@Suite("터미널 모델과 직원 사진 저장소")
struct TerminalAvatarWiringTests {
    private let agentsJSON = #"{"items":[{"profile":"atlas","display_name":"Atlas","role":null,"avatar_version":"v_example_1"},{"profile":"mira","display_name":"Mira","role":null}]}"#

    @Test("앱이 직원 목록을 읽으면 판 표시가 저장소로 가고, 연결을 닫으면 저장소가 비워진다")
    func crewListFeedsVersionsAndShutdownResets() async {
        let h = await TerminalHarness.make { $0.plugin("GET", "/agents", .ok(agentsJSON)) }
        defer { h.cleanup() }
        let m = h.model
        await m.perform(.showCrewManager)
        #expect(m.avatars.loadID(for: "atlas").version == "v_example_1")
        #expect(m.avatars.loadID(for: "mira").version == nil)
        let connected = m.avatars.loadID(for: "atlas")
        m.shutdown()
        #expect(m.avatars.loadID(for: "atlas").version == nil)
        #expect(m.avatars.loadID(for: "atlas").generation != connected.generation)
    }
}
