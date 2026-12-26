// HEJO 문자 도우미. launchd가 띄우고 `$HERMES_HOME/hejo_app/messages.sock`에서 요청을 받는다.
import Foundation
import HejoMessagesKit

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("HejoMessages: \(message)\n".utf8))
    exit(code)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--version"] {
    print(helperVersion)
    exit(0)
}
guard arguments.isEmpty else { fail("쓸 수 있는 인자는 --version뿐이다", code: 2) }
guard let home = ProcessInfo.processInfo.environment["HERMES_HOME"], home.hasPrefix("/") else {
    fail("HERMES_HOME에 절대 경로를 적어야 한다", code: 2)
}

// 보내는 명령이 먼저 끝나 글을 넘기던 통로가 끊겨도 도우미가 죽지 않게 한다.
signal(SIGPIPE, SIG_IGN)

let helper = await Helper.live()
let server: SocketServer
do {
    server = try SocketServer(
        path: home + "/hejo_app/messages.sock", servicePID: ServiceProcess.currentPID, answer: helper.answer)
} catch {
    fail("소켓을 만들지 못했다(오류 \((error as NSError).code))", code: 1)
}

await server.runUntilTerminated()
exit(0)
