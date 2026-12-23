import AppKit
import Testing
@testable import HejoApp

/// 그림의 한 점에서 가장 가까운 순수한 색 이름.
private func color(_ image: NSImage, x: CGFloat, y: CGFloat) -> String {
    guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
          let color = bitmap.colorAt(
            x: Int(x / image.size.width * CGFloat(bitmap.pixelsWide)), y: Int(y / image.size.height * CGFloat(bitmap.pixelsHigh))
          )?.usingColorSpace(.sRGB) else { return "없음" }
    let bits = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 > 0.5 }
    switch (bits[0], bits[1], bits[2]) {
    case (false, false, false): return "black"
    case (false, false, true): return "blue"
    case (false, true, true): return "cyan"
    case (true, false, true): return "magenta"
    case (true, true, false): return "yellow"
    case (true, true, true): return "white"
    case (true, false, false): return "red"
    case (false, true, false): return "green"
    }
}

/// 시험이 놓아 줄 때까지 기다리는 찍기.
@MainActor
private final class HeldRender {
    var started: [String] = []
    var active = 0
    var mostActive = 0
    var isOpen = false

    func render(_ name: String) -> ArtifactSnapshotQueue.Render {
        {
            self.started.append(name)
            self.active += 1
            self.mostActive = max(self.mostActive, self.active)
            while !self.isOpen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            self.active -= 1
            return Task.isCancelled ? nil : NSImage(size: CGSize(width: 1, height: 1))
        }
    }
}

@Suite("아티팩트 웹페이지 그림")
@MainActor
struct ArtifactWebSnapshotTests {
    /// 전체 시험에서는 주 스레드가 바빠 앱의 기본 시간이 모자랄 수 있다. 시간 제한은 `멈춘_페이지` 시험이 따로 본다.
    private static let patient = Duration.seconds(60)
    /// 앱이 함께 쓰는 줄은 다른 시험이 서버를 바꿀 때 비워진다.
    private let queue = ArtifactSnapshotQueue()

    /// 위에서부터: 매 프레임 그리는 파랑 300, 화면 높이만큼 나타나는 하늘, 보일 때 검어지는 200, 자홍 900.
    private let page = """
        <!doctype html><style>@keyframes show{from{opacity:0}to{opacity:1}}body{margin:0;background:yellow}canvas{display:block}</style>
        <canvas id=c width=1000 height=300></canvas>
        <div style='height:100vh;background:cyan;animation:show .2s both'></div>
        <div id=lazy style='height:200px'></div>
        <div style='height:900px;background:magenta'></div>
        <script>
        const g = document.getElementById('c').getContext('2d');
        (function draw() { g.fillStyle = 'blue'; g.fillRect(0, 0, 1000, 300); requestAnimationFrame(draw) })();
        const lazy = document.getElementById('lazy');
        new IntersectionObserver(e => { if (e[0].isIntersecting) lazy.style.background = 'black' }).observe(lazy);
        </script>
        """

    @Test func 카드_그림은_화면_밖에서도_그려지고_다시_찍지_않는다() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        #expect(await waitUntil { server.port != 0 })
        let html = page + "<img src='http://127.0.0.1:\(server.port)/x'>"
        let key = "시험-" + UUID().uuidString
        let image = try #require(await ArtifactWebSnapshot.thumbnail(key: key, html: html, limit: Self.patient, in: queue))
        // 720×640 화면을 절반으로 줄였다.
        #expect(image.size == CGSize(width: 360, height: 320))
        #expect(color(image, x: 180, y: 75) == "blue")
        #expect(color(image, x: 180, y: 250) == "cyan")
        #expect(await ArtifactWebSnapshot.thumbnail(key: key, html: html, in: queue) === image)
        #expect(server.connections == 0)
    }

    @Test func 전체_그림은_페이지_끝까지_담는다() async throws {
        let image = try #require(await ArtifactWebSnapshot.full(html: page, width: 600, limit: Self.patient, in: queue))
        // 화면 높이는 폭의 3/4인 450이다: 300 + 450 + 200 + 900.
        #expect(image.size == CGSize(width: 600, height: 1850))
        #expect(color(image, x: 300, y: 150) == "blue")
        #expect(color(image, x: 300, y: 525) == "cyan")
        #expect(color(image, x: 300, y: 850) == "black")
        #expect(color(image, x: 300, y: 1400) == "magenta")
        #expect(color(image, x: 300, y: 1840) == "magenta")
    }

    @Test func 아주_긴_페이지는_상한에서_잘린다() async throws {
        let html = "<!doctype html><body style='margin:0'><div style='height:9000px;background:red'></div><div style='height:9000px;background:blue'></div>"
        let image = try #require(await ArtifactWebSnapshot.full(html: html, width: 200, limit: Self.patient, in: queue))
        #expect(image.size == CGSize(width: 200, height: 10_000))
        #expect(color(image, x: 100, y: 8900) == "red")
        #expect(color(image, x: 100, y: 9900) == "blue")
    }

    // MARK: 직원이 그린 그림

    @Test func SVG를_격리해서_원래_크기로_그린다() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        #expect(await waitUntil { server.port != 0 })
        let svg = """
            <svg width="200" height="100"><script>document.documentElement.innerHTML = ''</script>
            <image href="http://127.0.0.1:\(server.port)/x" width="9" height="9"/><rect width="200" height="100" fill="blue"/>
            <g id="a"><rect x="100" width="10" height="100" fill="black"/></g><use xlink:href="#a" x="90"/></svg>
            """
        let image = try #require(await ArtifactWebSnapshot.drawing(svg, width: 800, limit: Self.patient, in: queue))
        #expect(image.size == CGSize(width: 200, height: 100))
        #expect((image.representations.map(\.pixelsWide).max() ?? 0) >= 800)
        #expect(color(image, x: 20, y: 50) == "blue")
        #expect(color(image, x: 195, y: 50) == "black")
        #expect(server.connections == 0)
    }

    @Test func 겹쳐_부풀린_SVG는_그리지_않는다() {
        func nested(_ depth: Int) -> String {
            let groups = (1...depth).map { "<g id=\"g\($0)\">" + String(repeating: "<use href=\"#g\($0 - 1)\"/>", count: 10) + "</g>" }
            return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 9 9\"><defs><g id=\"g0\"><rect width=\"1\" height=\"1\"/></g>"
                + groups.joined() + "</defs><use href=\"#g\(depth)\"/></svg>"
        }
        let start = ContinuousClock.now
        #expect(ArtifactDrawing(nested(3)) != nil)
        #expect(ArtifactDrawing(nested(6)) == nil && ArtifactDrawing(nested(30)) == nil)
        #expect(ArtifactDrawing("<svg><g id=\"a\"><use href=\"#a\"/><use href=\"#a\"/></g></svg>") == nil)
        #expect(ArtifactDrawing(nested(6).replacingOccurrences(of: "href=\"#", with: "z:href=\"#")) == nil)
        #expect(ArtifactDrawing("<svg><g id=\"a\"><use href=\"#%61\"/><use href=\"#%61\"/></g></svg>") == nil)
        #expect(ArtifactDrawing("<!DOCTYPE svg [<!ENTITY a \"b\">]><svg>&a;</svg>") == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func SVG만_그림으로_읽고_크기를_안다() {
        func size(_ attributes: String) -> CGSize? { ArtifactDrawing("\n<svg \(attributes)><rect/></svg>")?.size }
        #expect(size("viewBox=\"0 0 200 100\"") == CGSize(width: 200, height: 100))
        #expect(size("viewBox='0,0,200,100' width='50'") == CGSize(width: 50, height: 25))
        #expect(size("width='100%' height='72pt'") == CGSize(width: 300, height: 96))
        #expect(size("width='40px' height='20'") == CGSize(width: 40, height: 20))
        #expect(size("") == CGSize(width: 300, height: 150))
        #expect(ArtifactDrawing("<?xml version=\"1.0\"?><!-- <svg --><svg><rect/></svg>")?.source
            == "<?xml version=\"1.0\"?><!-- <svg --><svg xmlns=\"http://www.w3.org/2000/svg\"><rect/></svg>")
        #expect(ArtifactDrawing("<svg><rect") == nil)
        #expect(ArtifactDrawing("<p>글</p>") == nil)
    }

    @Test func 멈춘_페이지는_시간_안에_그만둔다() async {
        let start = ContinuousClock.now
        let image = await ArtifactWebSnapshot.capture(
            "<!doctype html><script>while (true) {}</script>", size: ArtifactWebSnapshot.page, limit: .seconds(1)) { _ in NSImage() }
        #expect(image == nil)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    // MARK: 줄

    @Test func 한_번에_하나씩_찍고_같은_것은_한_번만_찍는다() async {
        let queue = ArtifactSnapshotQueue(), held = HeldRender()
        let jobs = ["가", "가", "나", "나", "다"].map { key in Task { await queue.image(key: key, render: held.render(key)) } }
        #expect(await waitUntil { held.started == ["가"] })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(held.started == ["가"])
        held.isOpen = true
        var images: [NSImage?] = []
        for job in jobs { images.append(await job.value) }
        #expect(held.started == ["가", "나", "다"])
        #expect(held.mostActive == 1)
        #expect(images[0] != nil && images[0] === images[1] && images[2] === images[3])
    }

    @Test func 취소하면_줄에서_빠지고_함께_기다리던_이는_받는다() async {
        let queue = ArtifactSnapshotQueue(), held = HeldRender()
        let first = Task { await queue.image(key: "가", render: held.render("가")) }
        #expect(await waitUntil { held.started == ["가"] })
        let second = Task { await queue.image(key: "나", render: held.render("나")) }
        let sharing = [0, 1].map { _ in Task { await queue.image(key: "다", render: held.render("다")) } }
        try? await Task.sleep(for: .milliseconds(50))
        second.cancel()
        sharing[0].cancel()
        #expect(await second.value == nil)
        #expect(await sharing[0].value == nil)
        // 찍는 중인 것도 그만두면 다음 것이 시작한다.
        first.cancel()
        #expect(await first.value == nil)
        held.isOpen = true
        #expect(await sharing[1].value != nil)
        #expect(held.started == ["가", "다"])
    }

    @Test func 저장용은_기다리는_카드보다_먼저_찍는다() async {
        let queue = ArtifactSnapshotQueue(), held = HeldRender()
        let first = Task { await queue.image(key: "가", render: held.render("가")) }
        #expect(await waitUntil { held.started == ["가"] })
        let card = Task { await queue.image(key: "나", render: held.render("나")) }
        try? await Task.sleep(for: .milliseconds(50))
        let export = Task { await queue.image(key: nil, render: held.render("저장")) }
        try? await Task.sleep(for: .milliseconds(50))
        held.isOpen = true
        _ = (await first.value, await card.value, await export.value)
        #expect(held.started == ["가", "저장", "나"])
    }

    @Test func 예순_장까지_두고_오래_쓰지_않은_것부터_버린다() async {
        let queue = ArtifactSnapshotQueue(), held = HeldRender()
        held.isOpen = true
        for number in 1...60 { _ = await queue.image(key: "\(number)", render: held.render("\(number)")) }
        _ = await queue.image(key: "1", render: held.render("다시 1"))
        _ = await queue.image(key: "61", render: held.render("61"))
        #expect(held.started.count == 61)
        _ = await queue.image(key: "1", render: held.render("다시 1"))
        #expect(held.started.count == 61)
        _ = await queue.image(key: "2", render: held.render("다시 2"))
        #expect(held.started.last == "다시 2")
    }

    @Test func 비우면_기다리던_것도_그만두고_남기지_않는다() async {
        let queue = ArtifactSnapshotQueue(), held = HeldRender()
        let jobs = ["가", "나"].map { key in Task { await queue.image(key: key, render: held.render(key)) } }
        #expect(await waitUntil { held.started == ["가"] })
        try? await Task.sleep(for: .milliseconds(50))
        queue.clear()
        for job in jobs { #expect(await job.value == nil) }
        held.isOpen = true
        #expect(await queue.image(key: "가", render: held.render("새로 가")) != nil)
        #expect(held.started == ["가", "새로 가"])
    }
}
