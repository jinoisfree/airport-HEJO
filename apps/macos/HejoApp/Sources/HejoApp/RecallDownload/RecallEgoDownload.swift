import Darwin
import Foundation

struct RecallEgoRequest: Sendable {
    let id: UUID
    let space: String
    let tab: String
    let approved: Bool
    let senderVerified: Bool
    let expires: Date
}

actor RecallEgoDownload {
    enum Failure: Error { case unavailable, duplicate, rejected, cleanup }

    /// 운영 배포에서 실행 파일과 서비스 허용, Ego 임시 SSD, 이동 제한의 근거를
    /// 함께 제공할 수 있을 때만 연결한다. Mail 후보나 사용자 설정으로 만들지 않는다.
    private static let installation: (policy: Policy, executable: URL)? = nil
    static let shared = installation.map {
        RecallEgoDownload(policy: $0.policy, executable: $0.executable)
    } ?? RecallEgoDownload()
    static var available: Bool { installation?.policy.permitted == true }

    struct Policy: Sendable {
        let serviceAllowed: Bool
        let temporarySSDVerified: Bool
        let redirectsBlocked: Bool
        let privateDirectory: URL
        let exportPage: String
        let downloadAddress: String
        let button: String

        var permitted: Bool { serviceAllowed && temporarySSDVerified && redirectsBlocked }
    }

    /// ego-browser nodejs의 표준 입력 한 라운드. 출력과 진단은 모두 폐기한다.
    typealias Round = @Sendable (String) async throws -> Void
    private let policy: Policy?
    private let round: Round?
    private var consumed = Set<UUID>()
    private var busy = false
    private static let limit = 32 << 20

    init(policy: Policy? = nil, round: Round? = nil) {
        self.policy = policy
        self.round = round
    }

    init(policy: Policy, executable: URL) {
        let process = RecallEgoProcess(executable: executable, directory: policy.privateDirectory)
        self.init(policy: policy, round: process.run)
    }

    func download(_ request: RecallEgoRequest) async throws -> (format: String, data: Data) {
        let lifetime = request.expires.timeIntervalSinceNow
        guard let policy, let round, policy.permitted, policy.privateDirectory.isFileURL,
              request.approved, request.senderVerified,
              lifetime > 0, lifetime <= 86400, !request.space.isEmpty,
              request.tab.wholeMatch(of: /p[1-9][0-9]*/) != nil,
              !Task.isCancelled else { throw Failure.unavailable }
        guard !busy, consumed.insert(request.id).inserted else { throw Failure.duplicate }
        busy = true
        defer { busy = false }

        let directory = open(policy.privateDirectory.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard directory >= 0 else { throw Failure.unavailable }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw Failure.unavailable }
        let name = UUID().uuidString
        let path = policy.privateDirectory.appendingPathComponent(name).path
        let fd = openat(directory, name, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        func removeStagingFile() throws {
            guard unlinkat(directory, name, 0) == 0, fstat(fd, &info) == 0, info.st_nlink == 0
            else { throw Failure.cleanup }
        }
        do {
            let script = try downloadScript(request, policy, path: path, fd: fd)
            try Task.checkCancellation()
            try await round(script)
        } catch {
            try removeStagingFile()
            try Task.checkCancellation()
            throw Failure.rejected
        }
        try removeStagingFile()
        do {
            try Task.checkCancellation()
            guard request.expires > Date(), let data = try handle.read(upToCount: Self.limit + 1),
                  !data.isEmpty, data.count <= Self.limit else { throw Failure.rejected }
            let format: String
            if data.starts(with: [80, 75, 3, 4]) {
                format = "zip"
            } else {
                _ = try JSONSerialization.jsonObject(with: data)
                format = "json"
            }
            // 성공한 경우에만 별도 라운드로 종료한다. 사용자가 연 탭을 닫지 않는다.
            let space = try JSONEncoder().encode(request.space)
            try Task.checkCancellation()
            guard request.expires > Date() else { throw Failure.rejected }
            try await round("const task = await useTaskSpace(\(String(decoding: space, as: UTF8.self))); await task.finish({keep: []});")
            try Task.checkCancellation()
            guard request.expires > Date() else { throw Failure.rejected }
            return (format, data)
        } catch {
            try Task.checkCancellation()
            throw Failure.rejected
        }
    }

    private func downloadScript(_ request: RecallEgoRequest, _ policy: Policy,
                                path: String, fd: Int32) throws -> String {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.unavailable }
        let values = [
            "space": request.space, "tab": request.tab, "file": path,
            "device": String(info.st_dev), "inode": String(info.st_ino),
            "screen": policy.exportPage, "destination": policy.downloadAddress, "button": policy.button
        ]
        let config = try JSONEncoder().encode(values)
        return #"""
        const cfg = \#(String(decoding: config, as: UTF8.self));
        const limit = \#(Self.limit);
        const expires = \#(request.expires.timeIntervalSince1970 * 1000);
        const check = ok => { if (!ok) throw new Error("rejected"); };
        const screen = new URL(cfg.screen), destination = new URL(cfg.destination);
        for (const url of [screen, destination]) {
          check(url.protocol === "https:" && !url.username && !url.password &&
                !url.search && !url.hash && url.origin === screen.origin);
        }
        check(/^[\p{L} ]{1,64}$/u.test(cfg.button) && cfg.button.trim());
        const task = await useTaskSpace(cfg.space);
        const tab = async () => {
          const tabs = await task.tabs();
          check(tabs.length === 1 && tabs[0].label === cfg.tab && tabs[0].active &&
                tabs[0].openedBy === "unknown" && tabs[0].url === cfg.screen);
          return tabs[0].targetId;
        };
        const target = await tab();
        const page = task.page(cfg.tab);
        const ready = async () => {
          check(target && await tab() === target && await page.url() === cfg.screen);
          check(await page.evaluate(({screen, button}) => {
            if (location.href !== screen || document.querySelector("form,iframe,input,dialog,[role=dialog]")) return false;
            const matches = [...document.querySelectorAll("button")].filter(b => b.innerText.trim() === button);
            return matches.length === 1 && matches[0].checkVisibility() && !matches[0].disabled &&
                   !matches[0].form && !matches[0].closest("a,[aria-disabled=true]");
          }, {screen: cfg.screen, button: cfg.button}));
          check(Date.now() < expires);
        };
        await page.snapshot();
        await ready();
        const pending = page.waitForEvent("download", {timeout: 30000}).catch(() => null);
        let download;
        try {
          const receipt = await page.click('loc=role:button[name="' + cfg.button + '"]');
          download = await pending;
          check(download && !receipt.dialog && !receipt.popups?.length);
          check(download.url() === cfg.destination && Date.now() < expires);
          const untilExpiry = async fn => {
            let timer;
            try {
              return await Promise.race([fn(), new Promise((_, reject) => {
                timer = setTimeout(() => reject(new Error("expired")), Math.max(0, expires - Date.now()));
              })]);
            } finally { clearTimeout(timer); }
          };
          check(!(await untilExpiry(() => download.failure())));
          check(await tab() === target && await page.url() === cfg.screen && Date.now() < expires);
          const fs = await import("node:fs/promises");
          const flags = fs.constants;
          const source = await fs.open(await untilExpiry(() => download.path()), flags.O_RDONLY | flags.O_NOFOLLOW | flags.O_NONBLOCK);
          try {
            const stat = await source.stat();
            check(stat.isFile() && String(stat.dev) === cfg.device && stat.nlink === 1 &&
                  stat.size > 0 && stat.size <= limit);
            const buffer = Buffer.alloc(stat.size);
            check((await source.read(buffer)).bytesRead === stat.size);
            check((await source.stat()).size === stat.size);
            const output = await fs.open(cfg.file, flags.O_WRONLY | flags.O_NOFOLLOW | flags.O_NONBLOCK);
            try {
              const dest = await output.stat({bigint:true});
              check(dest.isFile() && dest.nlink === 1n && dest.size === 0n &&
                    String(dest.ino) === cfg.inode && String(dest.dev) === cfg.device);
              check(Date.now() < expires);
              await output.writeFile(buffer);
            } finally { await output.close(); }
          } finally { await source.close(); }
        } catch {
          download ??= await pending;
          if (download) await download.cancel();
          throw new Error("rejected");
        } finally {
          if (download) await download.delete();
        }
        """#
    }
}
