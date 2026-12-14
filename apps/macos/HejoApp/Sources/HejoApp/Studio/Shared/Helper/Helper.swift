import Darwin
import Foundation
import StudioIPC
import StudioIsolation

/// 서명된 개발실 헬퍼. 두 모드만 있다.
/// - `job`: 앱이 작업마다 띄운다. 표준 입출력이 앱 통로이고 작업 VM과 작업 소켓을 소유한다.
/// - `tool-bridge <job-id>`: Paseo 세션이 MCP 서버로 띄운다. 도구 `guest` 하나를 작업 소켓으로 중계한다.
/// 옛 일회 개발 요청(인자 없음)은 받지 않는다.
@main
struct Helper {
    static func main() async {
        // 앱이나 세션이 먼저 닫아도 정리를 끝낼 수 있어야 한다.
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "job" where arguments.count == 1:
            exit(await StudioJobHost.runProduct())
        case "tool-bridge" where arguments.count == 2 && StudioJobSocket.isIdentifier(arguments[1]):
            let bridge = StudioToolBridge(
                job: arguments[1],
                session: ProcessInfo.processInfo.environment[StudioToolBridge.sessionVariable],
                directory: try? StudioJobSocket.defaultDirectory(),
                peer: try? StudioSignaturePeer())
            await bridge.serve(input: .standardInput, output: .standardOutput)
            exit(0)
        default:
            exit(64)
        }
    }
}
