# HejoCore

HEJO 앱(HejoApp)이 쓰는 Swift 패키지다. Hermes 연결·인증·HTTP·SSE·페이지 로더와 계약 모델을 담고 **UI 코드와 외부 의존이 없다**
(Foundation과, 키체인 구현 한정으로 Security만 쓴다). 통신 계약의 원본은 [`docs/api-contract.md`](../../../docs/api-contract.md)이고
시험은 [`docs/api-examples/`](../../../docs/api-examples/)의 공용 예시를 그대로 읽는다.

- Swift 6(엄격한 동시성), macOS 14+, 시험은 Swift Testing(`import Testing`).
- 빌드·시험: 저장소 최상위에서 `swift build --package-path apps/macos/HejoCore`, `swift test --package-path apps/macos/HejoCore`.
- 시험은 `MockURLProtocol`과 프로토콜 대역만 쓴다. 실제 `~/.hermes`·키체인·네트워크 포트에 닿지 않는다.
- Command Line Tools만 있는 환경에서 `swift test`가 간헐적으로 `plugin for module 'TestingMacros' not found`로 실패하는 문제를
  `Package.swift`가 시험 타깃에 testing 플러그인 경로를 명시해 막는다(경로는 PATH의 `swift` 옆 툴체인에서 찾는다).

## 진입점(D·E가 쓰는 공개 API)

| 목적 | 타입·메서드 |
| --- | --- |
| 연결 한 번에 | `HejoConnector(credentialStore:).connect() -> ConnectionResult` (`state: ConnectionState`, `clients: HejoClients?`) |
| 연결 상태(위쪽 막대) | `ConnectionState`: `.connected(ConnectionInfo)` / `.authRequired(AuthRequirement)` / `.disconnected(HejoError)` |
| 로그인·해제 | `connector.login(provider:username:password:)`(게이트 모드), `connector.disconnect()` |
| Hermes 표준 API | `HermesClient`: `status()`, `authProviders()`, `passwordLogin(...)`, `currentUser()`, `profiles()`, `verifyAuthentication()`(비밀번호 로그인만, 게이트가 꺼진 Hermes는 `HejoError.passwordLoginRequired`) |
| 플러그인 전 경로 | `PluginClient`: `health`, `projects`/`createProject`/`project`/`updateProject`/`deleteProject`, `addMembers`/`removeMember`/`setLead`/`clearLead`, `topics`/`createTopic`/`topic`/`archiveTopic`, `messages`/`sendMessage(topicID:text:to:)`, `pending`/`respond(pendingID:choice:)`/`respond(pendingID:answers:)`, `settings`/`updateSettings`, `models(agent:)`, `context`, `hireTemplates`/`hire`, `summary`, `events(since:)` |
| 주소 감지 | `HermesDiscovery().probe() -> DiscoveryResult` (`.connectable` / `.authRequired` / `.failed`, 기본 `127.0.0.1:9119`) |
| 인증 정보 | `CredentialStore` 프로토콜, `KeychainCredentialStore`(서비스 이름 상수 `hejo.app.credentials`), 시험용 `InMemoryCredentialStore` |
| 점진 로딩 | `PageLoader<Item>`(액터) + `PageLoader.projects/topics/messages(client:…)` |
| 실시간 반영 | `PluginClient.events(since:)`가 내는 `StreamedEvent`(`id`, `HejoEvent` 9종)를 `loader.apply(event, …)`·`PendingBoard.apply(event)`에 넘긴다 |
| '내 답 필요 N' | `PendingBoard`: `needsAnswerCount`, `topicIDsNeedingAnswer`(이동 순서) |
| 편명 5칸 | `FlightNumber(number:)?.boardText` / `.fullCode`, `Topic.flightBoardText` |
| 오류 | `HejoError`(401 `.unauthorized` / 403 `.forbidden` / `.connectionFailed(.refused|.timeout)` / `.conflict(reason)` / `.cursorExpired` / `.noRecipient` / `.notAMember` / `.unsupportedSetting` …) |

모델은 계약 5절 그대로다: `Project`, `Member`, `Topic`(+짝인 개발 작업 `DevLink`), `Message`, `Delivery`, `Pending`(`.approval`/`.question`), `AgentSettings`(항목별 `applied`),
`ModelList`, `AgentContext`(`used`/`limit` null 허용), `HireTemplate`, `Summary`, `Page<Item>`(+`PageInfo`, 주제 목록의 `TopicCounts`).
상태 열거형은 `TopicStatus`·`MemberStatus`·`ProjectStatus`(+`ProjectStatus.summarize`)이고 단어는 시안 v23과 같다.
계약 상수 이름은 `ContractConstants`(페이지 한도, 글자 수 상한 등)에 있다.

## 사용 예

```swift
import HejoCore

let connector = HejoConnector(credentialStore: KeychainCredentialStore())
let result = await connector.connect()
switch result.state {
case .connected:
    let clients = result.clients!                       // clients.plugin: PluginClient
    let topics = PageLoader.topics(client: clients.plugin, projectID: "proj_1")
    await topics.loadInitial()                          // 처음 한 페이지
    // 화면이 스크롤될 때마다(첫·마지막으로 보이는 항목 id):
    await topics.viewportChanged(firstVisible: "topic_9", lastVisible: "topic_20")   // 끝에서 가까우면 다음 페이지를 미리 요청
    let state = await topics.state                      // items, hasMoreBelow, failure(재시도 표시), counts …
    if state.failure != nil { await topics.retry() }    // 사용자가 '재시도'를 눌렀을 때만(자동 재시도 없음)

    var board = PendingBoard(list: try await clients.plugin.pending())
    for try await streamed in try await clients.plugin.events(since: nil) {
        board.apply(streamed.event)                     // '내 답 필요 N' 갱신
        await topics.apply(streamed.event, projectID: "proj_1")
        // 끊기면 마지막 streamed.id를 since로 다시 연결하는 것은 호출자의 몫이다.
    }
case .authRequired(let requirement):
    break                                               // 게이트면 requirement.providers로 로그인 화면
case .disconnected(let error):
    break                                               // error로 거부·시간 초과·403·플러그인 미활성을 구별해 표시
}
```

## 동작 규칙(계약에서 온 것)

- **오류는 숨기지 않는다.** 401(자격)·403(권한)·연결 실패(거부/시간 초과)는 서로 다른 `HejoError`이고, 요청은 한 번만 나간다. 조용한 재시도·빈 결과 없음.
- **이벤트 스트림은 자동 재연결하지 않는다.** `cursor_expired`(`since` 만료)는 `events(since:)`가 던진다. 페이지를 다시 불러온 뒤 `since` 없이 다시 구독한다.
- **PageLoader**: 요청은 한 번에 하나(진행 중 호출은 무시), 같은 커서를 다시 요청하지 않는다. 보관 상한(`PageLoaderConfiguration.defaultMaxRetainedItems`)을 넘으면
  화면에서 먼 쪽 페이지부터 내린다(내린 쪽은 `hasMoreAbove/Below`가 다시 참). `cursor_expired`는 보이는 내용을 둔 채 처음(최신)부터 다시 불러와 교체한다(`generation` 증가).
  실패는 `state.failure`로 노출되고 보인 내용은 남는다. 메모리 전용이며 디스크에 쓰지 않는다.
- 방향: `before`는 표시 순서상 위쪽, `after`는 아래쪽이다. 프로젝트·주제는 `loadBelow`로, 메시지는 처음이 가장 최신이므로 `loadAbove`로 과거를 이어 받는다.
- 인증 정보(`HermesCredential`)는 `description`에 값을 드러내지 않고 키체인에만 저장한다.

## 파일 배치

`Sources/HejoCore/` — `Models/`(리소스·상태·편명·Hermes 모델), `Network/`(전송·`HermesClient`·`PluginClient`·`HejoError`), `Events/`(`SSEParser`·`HejoEvent`·반영 규칙·`PendingBoard`),
`Paging/`(`PageLoader`와 세 목록 생성자), `Connection/`(`HermesDiscovery`·`CredentialStore`·`HejoConnector`).
`Tests/HejoCoreTests/` — `ContractExampleTests`(공용 예시 재생·수 단정), `PageLoaderTests`, `SSEParserTests`, `FlightNumberTests`, `ErrorMappingTests`,
`ConnectionTests`, `ModelAndReducerTests`, `Support/`(`MockURLProtocol`·예시 파일 도구).
